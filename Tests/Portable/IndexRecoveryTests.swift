import Foundation
import XCTest
@testable import AgentMeterEngine

final class IndexRecoveryTests: IndexFixture {
  private func legacy() throws {
    let old = try IndexDatabase(url:Archive.file,write:true,create:true)
    try old.run("""
      PRAGMA journal_mode=WAL;
      CREATE TABLE profiles(id INTEGER PRIMARY KEY, identity TEXT UNIQUE);
      CREATE TABLE events(src INTEGER, eid TEXT, t INTEGER, model TEXT, session TEXT, fresh INTEGER, cached INTEGER, output INTEGER, w INTEGER, r INTEGER, UNIQUE(src,eid));
      CREATE TABLE cursors(key TEXT PRIMARY KEY,pos INTEGER);
      CREATE TABLE machine(t INTEGER PRIMARY KEY,data BLOB);
      INSERT INTO profiles VALUES(7,'0|~/.codex/sessions');
      INSERT INTO events VALUES(7,'prior',\(now-150),'demo','former',9,11,1,NULL,NULL);
      INSERT INTO cursors VALUES('legacy',1024);
      """)
  }

  func testPreviewMigrationAndRecoveryFromInterruptedUpgrade() throws {
    try isolated { _ in
      XCTAssertEqual(try invoke("status")["exists"] as? Bool,false)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      try legacy()
      let before = try invoke("preview")
      XCTAssertEqual(before["currentVersion"] as? Int,0)
      XCTAssertEqual(before["migrationRequired"] as? Bool,true)
      XCTAssertEqual(try facts(Archive()).first?.counts.total,21)
      XCTAssertTrue(IndexBackup.list(Archive.file).isEmpty)
      // An interrupted DDL transaction must not leave a new version marker.
      do {
        let conn = try IndexDatabase(url:Archive.file,write:true)
        try conn.run("BEGIN IMMEDIATE; CREATE TABLE attempted(id INTEGER); PRAGMA user_version=1")
      }
      XCTAssertEqual(try invoke("status")["currentVersion"] as? Int,0)
      do {
        let migrated = try Archive(write:true)
        XCTAssertEqual(migrated.version,IndexSchema.version)
        XCTAssertEqual(try migrated.positions()["legacy"],1024)
        XCTAssertEqual(try facts(migrated).first?.session,"CX-former")
        XCTAssertNil(try migrated.scalar("SELECT 1 FROM sqlite_master WHERE name='attempted'"))
        try migrated.save([("additional",event(now))],changes:["legacy":2048],samples:[])
      }
      XCTAssertEqual(try invoke("verify")["integrity"] as? String,"ok")
      XCTAssertEqual(try facts(Archive()).count,2)
      let names = IndexBackup.list(Archive.file)
      XCTAssertEqual(names.count,1)
      let name = try XCTUnwrap(names.first)
      XCTAssertTrue(name.hasPrefix("migration-"))
      let preview = try invoke("restore","--backup",name)
      XCTAssertEqual(preview["applied"] as? Bool,false)
      XCTAssertEqual(preview["events"] as? Int,1)
      XCTAssertEqual(try facts(Archive()).count,2)
      let applied = try invoke("restore","--backup",name,"--apply")
      XCTAssertEqual(applied["applied"] as? Bool,true)
      XCTAssertEqual(try Archive().positions()["legacy"],1024)
      XCTAssertEqual(try facts(Archive()).count,1)
      let recovery = try XCTUnwrap(applied["recoveryBackup"] as? String)
      XCTAssertTrue(recovery.hasPrefix("recovery-"))
      _ = try invoke("restore","--apply","--backup",recovery)
      XCTAssertEqual(try Archive().positions()["legacy"],2048)
      XCTAssertEqual(try facts(Archive()).count,2)
    }
  }

  func testOnlineBackupIncludesWALAndIgnoresPartialSnapshots() throws {
    try isolated { _ in
      var name = ""
      do {
        let db = try Archive(write:true)
        try db.save([("before",event(now-2))],changes:["pos":34],samples:[])
        name = try XCTUnwrap(try invoke("backup")["backup"] as? String)
        try db.save([("after",event(now))],changes:["pos":50],samples:[])
      }
      let dir = Archive.file.appendingPathExtension("snapshots")
      try Data("incomplete".utf8).write(to:dir.appendingPathComponent(".\(name).partial"))
      XCTAssertEqual(IndexBackup.list(Archive.file),[name])
      XCTAssertThrowsError(try invoke("restore","--backup","../\(name)","--apply"))
      XCTAssertEqual(try facts(Archive()).count,2)
      _ = try invoke("restore","--backup",name,"--apply")
      XCTAssertEqual(try Archive().positions()["pos"],34)
      XCTAssertEqual(try facts(Archive()).count,1)
      try Data("damaged".utf8).write(to:dir.appendingPathComponent(name))
      XCTAssertThrowsError(try invoke("restore","--backup",name,"--apply"))
      XCTAssertEqual(try Archive().positions()["pos"],34)
    }
  }

  func testNewerOrUnrelatedDatabaseRemainsUntouched() throws {
    try isolated { _ in
      let db = try IndexDatabase(url:Archive.file,write:true,create:true)
      try db.run("CREATE TABLE unrelated(n INTEGER); INSERT INTO unrelated VALUES(24)")
      XCTAssertThrowsError(try Archive(write:true))
      XCTAssertNil(try db.scalar("SELECT 1 FROM sqlite_master WHERE name='profiles'"))
      try db.run("PRAGMA user_version=12345")
      XCTAssertThrowsError(try Archive(write:true))
      XCTAssertThrowsError(try invoke("verify")) { XCTAssertEqual(($0 as? EngineFailure)?.code,2) }
      XCTAssertEqual(try db.scalar("PRAGMA user_version"),12345)
      XCTAssertEqual(try db.scalar("SELECT n FROM unrelated"),24)
      XCTAssertTrue(IndexBackup.list(Archive.file).isEmpty)
    }
  }

  func testExplicitRetentionPreservesCursorsAndPreventsReimport() throws {
    try isolated { _ in
      let boundary = midnight(now,-1), old = boundary-1
      var expired = event(old,source:1,session:"CC-gone")
      expired.counts.telemetry = ["tool-calls":1]
      expired.counts.lab = LabEvidence(runtime:"ollama")
      let quota = Sample(provider:1,minutes:300,used:12,reset:now+600,time:old)
      let edge = ExecutionTurn(source:0,session:"CX-a",key:"ba01020304050607",started:old-1,ended:old,aborted:false)
      do {
        let db = try Archive(write:true)
        try db.save([("old",expired),("new",event(boundary))],changes:["file":510],samples:[],
                    names:["CC-gone":"Test","CX-sample":"Active"],toolCalls:[(1,"old",[2])],
                    helperLinks:[(1,"old","CC-gone","child")],turns:[edge],quotas:[quota])
      }
      let preview = try invoke("retention","--days","2","--json")
      XCTAssertEqual(preview["eventsToExpire"] as? Int,1)
      XCTAssertEqual(preview["cutoff"] as? Int,boundary)
      XCTAssertEqual(try facts(Archive()).count,2)
      _ = try invoke("retention","--days","2","--apply")
      let db = try Archive(write:true)
      XCTAssertEqual(try facts(db).map(\.time),[boundary])
      XCTAssertEqual(try db.positions()["file"],510)
      XCTAssertEqual(db.names(),["CX-sample":"Active"])
      for name in ["turns","response_turns","helper_links","tool_calls","telemetry","lab_events","quota_samples"] {
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM \(name)"),0,name)
      }
      try db.save([("old",expired)],changes:["file":600],samples:[],toolCalls:[(1,"old",[2])],
                  index:IndexResult(now:now))
      XCTAssertEqual(try facts(db).count,1)
      XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM tool_calls"),0)
      try db.save([],changes:[:],samples:[],index:IndexResult(now:midnight(now,1)))
      XCTAssertTrue(try facts(db).isEmpty)
      XCTAssertEqual(try db.coverage()["retentionDays"] as? Int,2)
      _ = try invoke("retention","--days","all","--apply")
      XCTAssertTrue(try db.coverage()["retentionDays"] is NSNull)
    }
  }

  func testInvalidOperationsAreReadOnly() throws {
    try isolated { _ in
      for args in [["restore"], ["retention","--days","0","--apply"], ["retention","--days","36501"],
                   ["update","--budget-ms","0"], ["update","--budget-ms","1","--apply"],
                   ["preview","--apply"], ["backup","--apply"], ["verify","--json","--json"], ["unknown"]] {
        XCTAssertThrowsError(try IndexCommand.run(args,now:now)) {
          XCTAssertEqual(($0 as? EngineFailure)?.code,1,args.joined(separator:" "))
        }
      }
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }
}

extension IndexRecoveryTests {
  func testVersionOneUpgradePreservesCursorAndInvalidatesPriorReaders() throws {
    try isolated { _ in
      do {
        let db = try Archive(write:true)
        try db.save([("r",event(now-1))],changes:["position":2048],samples:[])
        try db.run("""
          DROP TABLE index_changes;
          UPDATE index_state SET value=11 WHERE key='generation';
          PRAGMA user_version=1;
          """)
      }
      let preview = try invoke("preview")
      XCTAssertEqual(preview["currentVersion"] as? Int,1)
      XCTAssertEqual(preview["generation"] as? Int,11)
      XCTAssertEqual(preview["migrationRequired"] as? Bool,true)
      XCTAssertEqual(try facts(Archive()).count,1)
      let upgraded = try Archive(write:true)
      XCTAssertEqual(upgraded.version,IndexSchema.version)
      XCTAssertEqual(try upgraded.positions()["position"],2048)
      XCTAssertGreaterThan(try upgraded.generation(),11)
      XCTAssertEqual(try upgraded.dirtyStart(since:11),0)
      XCTAssertEqual(IndexBackup.list(Archive.file).count,1)
    }
  }
}

extension IndexRecoveryTests {
  func testCopiedCheckpointedWALOpensWithoutSidecarsAndStaysReadOnly() throws {
    try isolated { dir in
      let original = dir.appendingPathComponent("upgraded.sqlite")
      do {
        let db = try Archive(write:true,url:original)
        try db.save([("original",event(now))],changes:["saved":10],samples:[])
        try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
      }
      let url = Archive.file
      try fm.copyItem(at:original,to:url)
      let bytes = try Data(contentsOf:url)
      XCTAssertFalse(fm.fileExists(atPath:url.path + "-wal"))
      XCTAssertFalse(fm.fileExists(atPath:url.path + "-shm"))
      let reader = try Archive()
      XCTAssertEqual(try facts(reader).first?.counts.fresh,10)
      XCTAssertThrowsError(try reader.run("DELETE FROM events"))
      XCTAssertEqual(try Data(contentsOf:url),bytes)
      XCTAssertEqual(try invoke("status")["exists"] as? Bool,true)
    }
  }
}

extension IndexRecoveryTests {
  private func guarded(_ days:String, revision:String) throws -> [String:Any] {
    try invoke("retention","--days",days,"--backup-first","--revision",revision,"--apply")
  }

  func testGuardedRetentionRejectsChangedSelectionClockAndArchive() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([("old",event(midnight(now,-4)))],changes:[:],samples:[])
      let revision = try XCTUnwrap(try invoke("retention","--days","2")["revision"] as? String)
      XCTAssertThrowsError(try guarded("3",revision:revision))
      XCTAssertThrowsError(try IndexCommand.applyRetention(2,revision:revision,to:db,now:midnight(now,1)))
      try db.save([("anotherOld",event(midnight(now,-8))),("new",event(now))],changes:["file":500],samples:[])
      XCTAssertThrowsError(try guarded("2",revision:revision)) { error in
        XCTAssertEqual((error as? EngineFailure)?.code,2)
        XCTAssertTrue((error as? EngineFailure)?.message.contains("index retention --days 2 --json") == true)
      }
      XCTAssertTrue(IndexBackup.list(Archive.file).isEmpty)
      XCTAssertEqual(try facts(db).count,3)
      let fresh = try XCTUnwrap(try invoke("retention","--days","2")["revision"] as? String)
      XCTAssertNotEqual(fresh,revision)
      let result = try guarded("2",revision:fresh)
      XCTAssertEqual(result["applied"] as? Bool,true)
      XCTAssertEqual(result["eventsToExpire"] as? Int,2)
      XCTAssertEqual(result["samplesToExpire"] as? Int,0)
      XCTAssertEqual(try facts(db).map(\.time),[now])
      let name = try XCTUnwrap(result["backup"] as? String)
      XCTAssertEqual(IndexBackup.list(Archive.file),[name])
      XCTAssertEqual(try invoke("restore","--backup",name)["events"] as? Int,3)
      XCTAssertThrowsError(try guarded("2",revision:fresh))
      XCTAssertEqual(IndexBackup.list(Archive.file),[name])
    }
  }

  func testGuardedRetentionBackupFailureDoesNotExpireAnything() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([("historic",event(midnight(now,-30)))],changes:[:],samples:[])
      let revision = try XCTUnwrap(try db.retention(5,at:now,apply:false)["revision"] as? String)
      let before = try db.generation()
      let blocker = Archive.file.appendingPathExtension("snapshots")
      try Data("existing unrelated file".utf8).write(to:blocker)
      XCTAssertThrowsError(try IndexCommand.applyRetention(5,revision:revision,to:db,now:now))
      XCTAssertEqual(try db.generation(),before)
      XCTAssertEqual(try facts(db).count,1)
      XCTAssertTrue(try db.coverage()["retentionDays"] is NSNull)
      XCTAssertEqual(try Data(contentsOf:blocker),Data("existing unrelated file".utf8))
      try fm.removeItem(at:blocker)
      try IndexLease.withWriter(Archive.file) {
        let applied = try IndexCommand.applyRetention(5,revision:revision,to:db,now:now)
        XCTAssertEqual(applied["applied"] as? Bool,true)
        XCTAssertNotNil(applied["backup"])
      }
      XCTAssertTrue(try facts(db).isEmpty)
    }
  }

  func testGuardedRetentionRequiresExplicitConfirmationAndBothFlags() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([("old",event(midnight(now,-14)))],changes:[:],samples:[])
      let preview = try invoke("retention","--days","2")
      let revision = try XCTUnwrap(preview["revision"] as? String)
      for flags in [["--revision",revision,"--apply"], ["--backup-first","--apply"],
                    ["--backup-first","--revision",revision], ["--backup-first","--revision","","--apply"]] {
        XCTAssertThrowsError(try IndexCommand.run(["retention","--days","2"]+flags,now:now))
      }
      XCTAssertTrue(IndexBackup.list(Archive.file).isEmpty)
      XCTAssertEqual(try facts(db).count,1)
    }
  }
}

extension IndexRecoveryTests {
  func testGuardedRetentionAcceptsOnlyProvenUnrelatedAppends() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      let old = midnight(now,-7)
      try db.save([("old",event(old))],changes:[:],samples:[])
      let initial = try XCTUnwrap(try invoke("retention","--days","3")["revision"] as? String)
      // A late measurement can change what would be deleted without changing
      // the number of rows. A fresh preview is required for such an update.
      try db.save([],changes:[:],samples:[],timings:[(0,"old",["ttft-ms":3])])
      XCTAssertThrowsError(try guarded("3",revision:initial))
      let beforeQuota = try XCTUnwrap(try invoke("retention","--days","3")["revision"] as? String)
      let historical = Sample(provider:0,minutes:300,used:10,reset:old+300,time:old)
      try db.save([],changes:[:],samples:[],quotas:[historical])
      XCTAssertThrowsError(try guarded("3",revision:beforeQuota))
      let prior = try XCTUnwrap(try invoke("retention","--days","3")["revision"] as? String)
      for i in 1...65 { try db.save([],changes:["cursor":i],samples:[]) }
      XCTAssertThrowsError(try guarded("3",revision:prior))
      let approved = try XCTUnwrap(try invoke("retention","--days","3")["revision"] as? String)
      try db.save([("just-now",event(now))],changes:["cursor":80],samples:[])
      let result = try guarded("3",revision:approved)
      XCTAssertEqual(result["applied"] as? Bool,true)
      XCTAssertEqual(try facts(db).map(\.time),[now])
      let name = try XCTUnwrap(result["backup"] as? String)
      XCTAssertEqual(try invoke("restore","--backup",name)["events"] as? Int,2)
    }
  }
}

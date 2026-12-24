import Foundation

// Exercise normal default paths, archive and readers without a developer profile.
@main struct Fresh {
  static func main() throws {
    let isolated = URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
    precondition(home.resolvingSymlinksInPath().path == isolated.path)
    precondition(sources == Source.defaults && available.count == 5)
    for src in sources { precondition(src.url.path.hasPrefix(home.path + "/")) }
    try ensureSupport()
    try JSONEncoder().encode(sources).write(to:Source.file)
    let h = History(), iso = ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(epoch()-2)))
    let reader = LogReader(h)
    if CommandLine.arguments.contains("helpers") {
      let archive=try Archive(write:true)
      let file=sources[0].url.appendingPathComponent("codex.jsonl")
      let context:ObjectMap=["type":"session_meta","payload":["cwd":"C:\\private\\Orchard\\"]]
      let start:ObjectMap=["type":"event_msg","timestamp":iso,"payload":["type":"task_started","turn_id":"one"]]
      let data=try JSONSerialization.data(withJSONObject:context)+Data([10])+JSONSerialization.data(withJSONObject:start)+Data([10])
      try data.write(to:file)
      reader.offsets[file.path]=UInt64(data.count)
      reader.read(file,false)
      precondition(h.names["CX-codex"]=="Orchard")
      reader.offsets[file.path]=0
      reader.read(file,false)
      let parent=sources[1].url.appendingPathComponent("example.jsonl")
      let dir=sources[1].url.appendingPathComponent("example/subagents/a/b")
      try fm.createDirectory(at:dir,withIntermediateDirectories:true)
      for (index,name) in ["","agent-0123456789","agent-9876543210"].enumerated() {
        let row:ObjectMap=["type":"assistant","timestamp":iso,"message":["id":"m\(index)","model":"claude-opus-5-6",
          "usage":["input_tokens":4,"cache_read_input_tokens":8,"output_tokens":6+index]]]
        let url=name.isEmpty ? parent : dir.appendingPathComponent(name+".jsonl")
        let line=try JSONSerialization.data(withJSONObject:row)+Data([10])
        try (line+line).write(to:url)
        reader.read(url,true)
      }
      // Simulate an old index before reattaching the persisted helper links.
      try archive.save(h.pending,changes:[:],samples:[],names:h.renamed)
      try archive.save([],changes:[:],samples:[],helperLinks:h.helperLinks)
      try archive.save([],changes:[:],samples:[],helperLinks:h.helperLinks)
      precondition(h.pending.count==3 && h.sessions["CC-example"]?.total==57)
      try JSONEncoder().encode(h.snapshot().meter).write(to:cache)
      return
    }
    let samples: [(Int,ObjectMap)] = [
      (0,["type":"token_usage_record","timestamp":iso,"payload":["response_id":"a","model":"gpt-6.3-astra",
         "usage":["input_tokens":23,"cached_input_tokens":20,"output_tokens":7]]]),
      (1,["type":"assistant","timestamp":iso,"message":["id":"b","model":"claude-opus-5-6",
         "stop_reason":"tool_use","content":[["type":"tool_use","id":"call-one","input":"omitted"]],
         "usage":["input_tokens":4,"cache_read_input_tokens":8,"cache_creation_input_tokens":2,"output_tokens":6]]]),
      (4,["timestamp":epoch()-2,"params":["update":["sessionUpdate":"turn_completed",
         "usage":["inputTokens":9,"cachedReadTokens":4,"outputTokens":1]]]])
    ]
    for (i,line) in samples {
      let url = sources[i].url.appendingPathComponent(i == 4 ? "updates.jsonl" : "sample.jsonl")
      let data = try JSONSerialization.data(withJSONObject:line) + Data([10])
      try (data + data).write(to:url)
      reader.read(url,i == 1,profile:i)
    }
    precondition(h.pending.count == 3)
    let archive = try Archive(write:true)
    let load = Load(t:h.now,seconds:60,cores:8,physical:100000,systemCPU:30,swap:nil,thermal:"Unknown",
      diskRead:nil,diskWrite:nil,cpu:80,memory:4096,written:120,direct:100,children:20,other:nil,visible:3,sampled:3)
    let linked = [ImpactRow(id:10,parent:1,root:10,name:"claude",provider:"Claude",child:false,cpu:50),
                  ImpactRow(id:11,parent:10,root:10,name:"shell",provider:"Claude",child:true,cpu:10),
                  ImpactRow(id:12,parent:11,root:12,name:"codex",provider:"Codex",child:false,cpu:20)]
    try JSONEncoder().encode(Impact(load:load,rows:linked,notes:[])).write(to:Impact.file)
    try String(h.now).write(to:isolated.appendingPathComponent("when"),atomically:true,encoding:.utf8)
    try archive.save(h.pending,changes:[:],samples:[load],toolCalls:h.toolCalls)
    let restarted = LogReader(History())
    let path = sources[1].url.appendingPathComponent("sample.jsonl")
    var row = samples[1].1
    var message = row["message"] as! ObjectMap
    message["content"] = [["type":"tool_use","id":"call-two","input":"omitted"]]
    row["message"] = message
    let second = try JSONSerialization.data(withJSONObject:row) + Data([10])
    let original = try Data(contentsOf:path)
    try (original + second + second).write(to:path)
    restarted.read(path,true)
    try Archive(write:true).save(restarted.h.pending,changes:[:],samples:[],toolCalls:restarted.h.toolCalls)
    try JSONEncoder().encode(h.snapshot().meter).write(to:cache)
    print("PASS • isolated profile detected all default paths and imported deduplicated records")
  }
}

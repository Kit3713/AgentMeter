import { spawn } from "node:child_process";
import { Installation, locate } from "./install";
import { Config, Report, decode, watchArgs } from "./report";

export type Status = "Opening" | "Unavailable" | "No CLI" | "Incompatible" | "Timed out";
const epoch = () => Math.floor(Date.now() / 1000);

// The CLI caps each JSON document at 16 KiB. Handle split Unicode and CRLF
// without buffering an unbounded line or accepting an incomplete document.
export class Lines {
  private tail = Buffer.alloc(0);

  push(chunk: Buffer, receive: (input: unknown) => void): void {
    if (chunk.length > 128 * 1024) throw new Error("Unexpected output");
    let start = 0;
    while (start < chunk.length) {
      const end = chunk.indexOf(10, start);
      const part = chunk.subarray(start, end < 0 ? chunk.length : end);
      if (this.tail.length + part.length > 16_385) throw new Error("Oversized report");
      this.tail = Buffer.concat([this.tail, part]);
      if (end < 0) return;
      const line = new TextDecoder("utf-8", { fatal: true }).decode(this.tail);
      this.tail = Buffer.alloc(0);
      receive(JSON.parse(line));
      start = end + 1;
    }
  }
}

function launch({ executable, cwd, env }: Installation, args: string[]) {
  return spawn(executable, args, { shell: false, windowsHide: true, cwd, env, stdio: ["ignore", "pipe", "ignore"] });
}

// Own one fixed read-only child at a time. Late discovery and buffered output
// cannot re-populate the status after pausing, switching pins or losing focus.
export class Feed {
  private revision = 0;
  private desired?: Config;
  private discovering = false;
  private stop?: () => void;

  constructor(private readonly display: (value: Status | Report) => void,
              private readonly find = locate, private readonly open = launch) {}

  change(next?: Config): void {
    ++this.revision;
    this.desired = next;
    if (this.stop) this.stop();
    if (next) this.display("Opening");
    void this.start();
  }
  dispose(): void { this.change(); }

  private async start(): Promise<void> {
    if (this.discovering || this.stop || !this.desired) return;
    const id = this.revision;
    const config = this.desired;
    this.discovering = true;
    const tool = await this.find().catch(() => undefined);
    this.discovering = false;
    if (id !== this.revision) { void this.start(); return; }
    if (!tool) { this.display("No CLI"); return; }
    let child: ReturnType<typeof launch>;
    try { child = this.open(tool, watchArgs(config)); }
    catch { this.display("Unavailable"); return; }

    const lines = new Lines();
    let stopped = false;
    let timeout: NodeJS.Timeout;
    let force: NodeJS.Timeout | undefined;
    const stop = () => {
      if (stopped) return;
      stopped = true;
      clearTimeout(timeout);
      child.kill();
      force = setTimeout(() => child.kill("SIGKILL"), 1500);
      force.unref();
    };
    this.stop = stop;
    const fail = (reason: Status) => {
      if (stopped || id !== this.revision) return;
      stop();
      this.display(reason);
    };
    const expect = (seconds: number) => {
      clearTimeout(timeout);
      timeout = setTimeout(() => fail("Timed out"), seconds * 1000);
      timeout.unref();
    };
    expect(12);
    child.on("error", () => fail("Unavailable"));
    child.stdout.on("error", () => fail("Unavailable"));
    child.stdout.on("data", (chunk: Buffer) => {
      if (id !== this.revision || stopped) return;
      try {
        lines.push(chunk, input => {
          if (id !== this.revision || stopped) return;
          const reading = decode(input, config, epoch());
          if (!reading) throw new Error("Unsupported report");
          expect(config.interval + 12);
          this.display(reading);
        });
      } catch { fail("Incompatible"); }
    });
    child.once("close", () => {
      clearTimeout(timeout);
      clearTimeout(force);
      this.stop = undefined;
      if (id !== this.revision) { void this.start(); return; }
      if (!stopped) this.display("Unavailable");
    });
  }
}

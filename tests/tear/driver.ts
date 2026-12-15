import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import path from "node:path";
import { createInterface, type Interface } from "node:readline";

/** The app's test binary (build.sh links it); each driver is one of its #[ignore]d tests. */
const BIN = path.resolve(import.meta.dir, "bin/hushrelay-tests");

/** One driver process speaking JSON lines: an action in, a `TEAR <snapshot>` line out. The test runner's own lines are skipped. */
export class Driver<Snap> {
  private readonly proc: ChildProcessWithoutNullStreams;
  private readonly lines: Interface;
  private readonly waiting: Array<{ resolve: (s: Snap) => void; reject: (e: Error) => void }> = [];
  private stderr = "";

  constructor(test: string) {
    this.proc = spawn(BIN, [test, "--exact", "--ignored", "--nocapture", "--test-threads=1"], {
      stdio: ["pipe", "pipe", "pipe"],
    });
    this.lines = createInterface({ input: this.proc.stdout });
    this.lines.on("line", (line) => {
      const at = line.indexOf("TEAR ");
      if (at < 0) return;
      const next = this.waiting.shift();
      if (!next) return;
      try {
        next.resolve(JSON.parse(line.slice(at + 5)) as Snap);
      } catch (err) {
        next.reject(new Error(`bad snapshot from ${test}: ${line} (${String(err)})`));
      }
    });
    this.proc.stderr.on("data", (chunk: Buffer) => {
      this.stderr += chunk.toString();
    });
    this.proc.on("exit", (code, signal) => {
      const err = new Error(`driver ${test} exited (code=${String(code)}, signal=${String(signal)}): ${this.stderr}`);
      while (this.waiting.length > 0) this.waiting.shift()!.reject(err);
    });
  }

  send(action: object): Promise<Snap> {
    return new Promise<Snap>((resolve, reject) => {
      this.waiting.push({ resolve, reject });
      this.proc.stdin.write(JSON.stringify(action) + "\n");
    });
  }

  /** Ends stdin so the driver removes its temporary folder and exits. */
  async close(): Promise<void> {
    this.lines.close();
    const exited = new Promise<void>((resolve) => this.proc.once("exit", () => resolve()));
    this.proc.stdin.end();
    await Promise.race([exited, new Promise<void>((resolve) => setTimeout(resolve, 5_000))]);
    if (this.proc.exitCode === null) this.proc.kill("SIGKILL");
  }
}

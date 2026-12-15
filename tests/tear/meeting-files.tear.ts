import { assert, choice, host, test, type Choice } from "@anomaly/tear/mbt";
import { Driver } from "./driver";

// Meeting files added, replaced and undone, the expiry pass's `.replaced` sweep, and audio imports'
// final passes, abandoned recoveries and launch sweep: src/meeting/import/undo.rs, finish.rs,
// recovery.rs and sweep.rs, through `meeting::tear_driver_tests::serve_meeting_files`.

type Act =
  | { op: "add"; file: "A" | "B" | "A2"; replace: boolean }
  | { op: "undo" }
  | { op: "check" }
  | { op: "edit" }
  | { op: "lose_record" }
  | { op: "expiry" }
  | { op: "import_audio" }
  | { op: "final_pass"; id: string; outcome: "ok" | "fail" | "quit" }
  | { op: "abandon"; id: string }
  | { op: "launch" };

interface Import {
  id: string;
  audioImport: boolean;
  status: string;
  error: boolean;
  pending: boolean;
  tracks: number;
}

interface Snap {
  error: string | null;
  record: { added: string; previous: string | null } | null;
  root: string[];
  held: string[];
  trashed: string[];
  seen: string[];
  sweptNamed: string[];
  imports: Import[];
  sources: { id: string; intact: boolean }[];
}

const files = host<Driver<Snap>, Act, null, Snap>({
  open: () => new Driver<Snap>("meeting::tear_driver_tests::serve_meeting_files"),
  async act(driver, a) {
    last.set(driver, await driver.send(a));
    return null;
  },
  async observe(driver) {
    return last.get(driver) ?? driver.send({ op: "observe" });
  },
  close: (driver) => driver.close(),
});
const last = new WeakMap<Driver<Snap>, Snap>();

/** Still to be transcribed: a final pass may run on it. */
const pending = (i: Import) => i.status === "Transcribing" || (i.status === "Interrupted" && !i.error);
/** Nothing will transcribe it again: transcribed, failed, or abandoned with an error. */
const settled = (i: Import) => i.status === "Complete" || i.status === "Failed" || (i.status === "Interrupted" && i.error);

export default test<Act, Record<string, never>, { files: typeof files }>({
  id: "meeting-files",
  maxSteps: 24,
  hosts: { files },
  state: () => ({}),

  choices(w): Choice<Act>[] {
    const s = w.snapshots.files;
    const out: Choice<Act>[] = [
      choice<Act>({ op: "add", file: "A", replace: false }, 2),
      choice<Act>({ op: "add", file: "B", replace: false }, 2),
      choice<Act>({ op: "add", file: "A2", replace: true }, 3),
      choice<Act>({ op: "add", file: "A2", replace: false }, 1),
      choice<Act>({ op: "undo" }, 3),
      choice<Act>({ op: "check" }, 1),
      choice<Act>({ op: "lose_record" }, 1),
      choice<Act>({ op: "expiry" }, 3),
      choice<Act>({ op: "launch" }, 1),
    ];
    if (s?.record) out.push(choice<Act>({ op: "edit" }, 1));
    if ((s?.sources.length ?? 0) < 3) out.push(choice<Act>({ op: "import_audio" }, 2));
    for (const i of s?.imports ?? []) {
      if (!i.audioImport || !pending(i)) continue;
      out.push(
        choice<Act>({ op: "final_pass", id: i.id, outcome: "ok" }),
        choice<Act>({ op: "final_pass", id: i.id, outcome: "fail" }),
        choice<Act>({ op: "final_pass", id: i.id, outcome: "quit" }),
        choice<Act>({ op: "abandon", id: i.id }),
      );
    }
    return out;
  },

  act(w, a) {
    w.hosts.files.send(a);
  },

  check(w) {
    const s = w.snapshots.files;
    if (s.record) {
      assert(s.root.includes(s.record.added), "undo-record-names-a-live-meeting", `the Undo names ${s.record.added}, which is gone`);
      if (s.record.previous) {
        assert(
          s.held.includes(s.record.previous),
          "undo-record-names-a-held-meeting",
          `the Undo would put back ${s.record.previous}, which is no longer held`,
        );
      }
    }
    assert(s.sweptNamed.length === 0, "sweep-never-trashes-a-named-meeting", `the expiry sweep trashed ${s.sweptNamed.join(", ")}, which the Undo named`);
    const lost = s.seen.filter((id) => !s.root.includes(id) && !s.held.includes(id) && !s.trashed.includes(id));
    assert(lost.length === 0, "no-meeting-lost", `gone without reaching the Trash: ${lost.join(", ")}`);
    for (const i of s.imports.filter((i) => i.audioImport && settled(i))) {
      assert(i.tracks === 0, "imported-audio-never-outlives-its-import", `${i.id} is ${i.status}${i.error ? " with an error" : ""} and still has ${i.tracks} track(s)`);
    }
    for (const source of s.sources) {
      assert(source.intact, "source-file-untouched", `the person's file for ${source.id} changed or is gone`);
    }
  },
});

import { assert, choice, host, test, type Choice } from "@anomaly/tear/mbt";
import { Driver } from "./driver";

// The names of meetings' exported Markdown in one folder: the first export, a rewrite of the same
// file, Descriptive meeting file names' rename, and files the person saves or deletes there.
// src/meeting/export_name.rs, notes_file.rs and transcript.rs, through
// `meeting::tear_driver_tests::serve_export_names`. Meetings 0 to 2 start in the same minute.
// A meeting's `path` is the file Hushrelay takes as that meeting's (`exported_markdown`): the one a
// rename moves, a rewrite touches and Delete sends to the Trash.

const TITLES = ["Standup", "standup", "Standup (2)", "Review", "Standup/Daily"] as const;
const MEETINGS = [0, 1, 2, 3] as const;

type Act =
  | { op: "finish"; m: number }
  | { op: "rewrite"; m: number }
  | { op: "rename"; m: number; title: string }
  | { op: "theirs"; m: number; title: string }
  | { op: "delete_file"; m: number };

interface Meeting {
  id: string;
  title: string;
  path: string | null;
  exists: boolean;
  own: boolean;
}

interface Snap {
  error: string | null;
  before: string | null;
  meetings: Meeting[];
  theirs: { name: string; intact: boolean }[];
}

interface State {
  /** The last action. */
  last: Act | null;
  finished: number[];
  /** Meetings whose exported file the person deleted. */
  deleted: number[];
}

const last = new WeakMap<Driver<Snap>, Snap>();
const names = host<Driver<Snap>, Act, null, Snap>({
  open: () => new Driver<Snap>("meeting::tear_driver_tests::serve_export_names"),
  async act(driver, a) {
    last.set(driver, await driver.send(a));
    return null;
  },
  async observe(driver) {
    return last.get(driver) ?? driver.send({ op: "observe" });
  },
  close: (driver) => driver.close(),
});

export default test<Act, State, { names: typeof names }>({
  id: "export-names",
  maxSteps: 20,
  hosts: { names },
  state: () => ({ last: null, finished: [], deleted: [] }),

  choices(w): Choice<Act>[] {
    const out: Choice<Act>[] = [];
    for (const m of MEETINGS) {
      // A final pass exports a meeting once.
      if (!w.state.finished.includes(m)) out.push(choice<Act>({ op: "finish", m }, 3));
      else {
        out.push(choice<Act>({ op: "rewrite", m }, 2), choice<Act>({ op: "delete_file", m }, 1));
      }
      for (const title of TITLES) {
        out.push(choice<Act>({ op: "rename", m, title }, 1), choice<Act>({ op: "theirs", m, title }, 1));
      }
    }
    return out;
  },

  act(w, a) {
    w.state.last = a;
    if (a.op === "finish") w.state.finished.push(a.m);
    if (a.op === "delete_file" && !w.state.deleted.includes(a.m)) w.state.deleted.push(a.m);
    w.hosts.names.send(a);
  },

  check(w) {
    const s = w.snapshots.names;
    const live = s.meetings.filter((m) => m.path && m.exists);
    // The person deleting a meeting's file frees its name for another meeting's export or a file of
    // their own; that file is never the first meeting's. Only a file the person deleted is lost.
    for (const m of w.state.finished.filter((m) => !w.state.deleted.includes(m))) {
      const kept = s.meetings[m]!;
      assert(kept.path !== null && kept.exists, "an-export-the-person-kept-stays-the-meetings", `${kept.id} lost its exported file`);
    }
    // APFS and NTFS compare names without case, so two spellings of one name are one file.
    const keys = live.map((m) => m.path!.normalize("NFC").toLowerCase());
    assert(new Set(keys).size === keys.length, "distinct-meetings-never-share-a-file", live.map((m) => `${m.id}: ${m.path}`).join("; "));
    for (const m of live) {
      assert(m.own, "each-file-holds-its-own-meeting", `${m.path}, ${m.id}'s file, holds another meeting's transcript`);
    }
    for (const file of s.theirs) {
      assert(file.intact, "the-persons-files-untouched", `${file.name} was overwritten or moved`);
    }
    const a = w.state.last;
    const now = a ? s.meetings[a.m] : null;
    if (a && now && s.before && !s.error) {
      if (a.op === "rewrite") {
        assert(now.path === s.before, "re-export-is-stable", `rewriting ${now.id} moved its file from ${s.before} to ${now.path}`);
      }
      // A rename may move a numbered name back to the plain one once it is free (export_name.rs), so
      // only a rewrite promises the same path.
    }
  },
});

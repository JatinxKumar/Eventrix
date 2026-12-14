import { useEffect, useRef, useState } from "react";
import { getSupabaseClient } from "../lib/supabaseClient";

interface Entry {
  id: string;
  name: string;
  team: string | null;
  reference: string;
  checked_in: string | null;
  certificate: string | null;
}
interface Round {
  id: string;
  title: string;
  max_marks: number;
  scheduled_at: string | null;
  status?: string;
}
interface Score {
  round_id: string;
  registration_id?: string;
  name?: string;
  score: number | null;
  rank: number | null;
}
interface EventData {
  entries?: Entry[];
  rounds: Round[];
  scores: Score[];
  qualified_rounds?: string[];
}
interface QRDetector {
  detect(video: HTMLVideoElement): Promise<{ rawValue: string }[]>;
}

const field = "rounded-lg border p-2";
const button = "rounded-lg bg-violet-700 px-3 py-2 text-white disabled:opacity-50";

export function EvaluationEvent({ eventId, mode }: { eventId: string; mode?: string }) {
  const [data, setData] = useState<EventData>();
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [code, setCode] = useState("");
  const [search, setSearch] = useState("");
  const [round, setRound] = useState("");
  const [camera, setCamera] = useState(false);
  const video = useRef<HTMLVideoElement>(null);
  const staff = Boolean(mode);

  useEffect(() => {
    let active = true;
    const load = async () => {
      const { data, error } = await getSupabaseClient().rpc(
        staff ? "evaluation_event" : "evaluation_public",
        staff ? { event_key: eventId, operation: "read" } : { event_key: eventId },
      );
      if (!active) return;
      if (error || !data) setMessage(error?.message ?? "Event results are unavailable.");
      else setData(data);
    };
    void load();
    const timer = staff ? window.setInterval(load, 15000) : undefined;
    return () => {
      active = false;
      window.clearInterval(timer);
    };
  }, [eventId, staff]);

  const act = async (operation: string, payload: Record<string, unknown> = {}) => {
    if (busy) return;
    setBusy(true);
    setMessage("");
    try {
      const client = getSupabaseClient();
      const result = await client.rpc("evaluation_event", {
        event_key: eventId,
        operation,
        payload,
      });
      if (result.error || result.data?.updated !== true) {
        setMessage(result.error?.message ?? "The operation was not confirmed.");
        return;
      }
      const refreshed = await client.rpc("evaluation_event", {
        event_key: eventId,
        operation: "read",
      });
      if (refreshed.error || !refreshed.data)
        setMessage("Saved. Refresh to see the updated event.");
      else {
        setData(refreshed.data);
        setMessage("Saved.");
      }
    } finally {
      setBusy(false);
    }
  };

  useEffect(() => {
    if (!camera) return;
    const Detector = (
      window as Window & { BarcodeDetector?: new (options: { formats: string[] }) => QRDetector }
    ).BarcodeDetector;
    let stopped = false;
    let stream: MediaStream | undefined;
    let timer: number | undefined;
    const scan = async () => {
      try {
        if (!navigator.mediaDevices)
          throw new Error(
            "Camera QR scanning is unavailable here. Enter the registration reference below.",
          );
        stream = await navigator.mediaDevices.getUserMedia({
          video: { facingMode: "environment" },
        });
        if (stopped || !video.current) {
          stream.getTracks().forEach((track) => track.stop());
          return;
        }
        const target = video.current;
        target.srcObject = stream;
        await target.play();
        const detector = Detector ? new Detector({ formats: ["qr_code"] }) : undefined;
        const canvas = document.createElement("canvas");
        const context = canvas.getContext("2d", { willReadFrequently: true });
        let decode: typeof import("jsqr").default | undefined;
        const fallbackDecode = async () => {
          if (!context || !target.videoWidth || !target.videoHeight) return;
          decode ??= (await import("jsqr")).default;
          const scale = Math.min(1, 720 / target.videoWidth);
          canvas.width = Math.max(1, Math.round(target.videoWidth * scale));
          canvas.height = Math.max(1, Math.round(target.videoHeight * scale));
          context.drawImage(target, 0, 0, canvas.width, canvas.height);
          const pixels = context.getImageData(0, 0, canvas.width, canvas.height);
          return decode(pixels.data, pixels.width, pixels.height)?.data;
        };
        const frame = async () => {
          if (stopped) return;
          try {
            const result = detector
              ? await detector
                  .detect(target)
                  .then((items) => items[0]?.rawValue)
                  .catch(fallbackDecode)
              : await fallbackDecode();
            if (stopped) return;
            if (result) {
              setCode(result);
              setCamera(false);
              return;
            }
            timer = window.setTimeout(frame, 150);
          } catch {
            setMessage("Scan failed. Enter the reference manually.");
            setCamera(false);
          }
        };
        await frame();
      } catch (error) {
        if (!stopped) {
          setMessage(error instanceof Error ? error.message : "Camera unavailable.");
          setCamera(false);
        }
      }
    };
    void scan();
    return () => {
      stopped = true;
      window.clearTimeout(timer);
      stream?.getTracks().forEach((track) => track.stop());
    };
  }, [camera]);

  const entries = data?.entries ?? [];
  const visible = entries.filter((row) =>
    [row.name, row.team, row.reference].some((value) =>
      value?.toLowerCase().includes(search.toLowerCase()),
    ),
  );
  const exportCsv = () => {
    const escape = (value: string | null) =>
      '"' + (value ?? "").replace(/^[=+@\-\t\r\n]/, "'$&").replaceAll('"', '""') + '"';
    const csv = [
      "Name,Team,Reference,Checked in",
      ...visible.map((item) =>
        [item.name, item.team, item.reference, item.checked_in].map(escape).join(","),
      ),
    ].join("\r\n");
    const url = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
    const link = document.createElement("a");
    link.href = url;
    link.download = "event-participants.csv";
    link.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
  };

  return (
    <section className="space-y-4 overflow-auto rounded-xl border bg-white p-4 text-zinc-900">
      {message && <p role="status">{message}</p>}
      {!data && !message && <p>Loading event data…</p>}
      {data && staff && (
        <>
          <p>
            {entries.length} confirmed · {entries.filter((item) => item.checked_in).length} checked
            in · {entries.filter((item) => item.certificate).length} certificates
          </p>
          {(mode === "attendance" || mode === "all") && (
            <div className="space-y-2">
              <button type="button" className={button} onClick={() => setCamera(!camera)}>
                {camera ? "Stop camera" : "Scan QR"}
              </button>
              {camera && <video ref={video} muted playsInline className="max-h-72" />}
              <form
                className="flex flex-wrap gap-2"
                onSubmit={(e) => {
                  e.preventDefault();
                  void act("check_in", { code });
                }}
              >
                <input
                  className={field}
                  aria-label="Pass token or registration reference"
                  placeholder="Pass token or registration reference"
                  value={code}
                  onChange={(e) => setCode(e.target.value)}
                  required
                />
                <button className={button} disabled={busy}>
                  Check in
                </button>
              </form>
            </div>
          )}
          {(mode === "participants" ||
            mode === "attendance" ||
            mode === "certificates" ||
            mode === "all") && (
            <>
              <div className="flex flex-wrap gap-2">
                <input
                  className={field}
                  aria-label="Search registrations"
                  placeholder="Name, team or reference"
                  value={search}
                  onChange={(e) => setSearch(e.target.value)}
                />
                <button className={button} onClick={exportCsv}>
                  Export CSV
                </button>
                {(mode === "certificates" || mode === "all") && (
                  <button className={button} disabled={busy} onClick={() => void act("issue")}>
                    Issue certificates for checked-in participants
                  </button>
                )}
              </div>
              {visible.length === 0 && <p>No matching registrations.</p>}
              <ul className="divide-y">
                {visible.map((entry) => (
                  <li className="py-2" key={entry.id}>
                    {entry.name} · {entry.team ?? "Individual"} ·{" "}
                    {entry.reference ?? "No reference"} ·{" "}
                    {entry.checked_in
                      ? new Date(entry.checked_in).toLocaleString()
                      : "Not checked in"}{" "}
                    {entry.certificate && (
                      <a className="underline" href={`/certificate/${entry.certificate}`}>
                        Certificate
                      </a>
                    )}
                  </li>
                ))}
              </ul>
            </>
          )}
          {(mode === "rounds" || mode === "all") && (
            <>
              <form
                className="flex flex-wrap gap-2"
                onSubmit={(e) => {
                  e.preventDefault();
                  const values = new FormData(e.currentTarget);
                  const schedule = String(values.get("schedule") ?? "");
                  void act("round", {
                    round_id: values.get("edit"),
                    title: values.get("title"),
                    description: values.get("description"),
                    max_marks: values.get("max"),
                    qualification_limit: values.get("qualification_limit"),
                    qualification_min_score: values.get("qualification_min_score"),
                    scheduled_at: schedule ? new Date(schedule).toISOString() : null,
                  });
                }}
              >
                <select className={field} aria-label="Round to edit" name="edit">
                  <option value="">New round</option>
                  {data.rounds
                    .filter((item) => item.status !== "completed")
                    .map((item) => (
                      <option key={item.id} value={item.id}>
                        {item.title}
                      </option>
                    ))}
                </select>
                <input
                  className={field}
                  name="title"
                  aria-label="Round title"
                  placeholder="Round title"
                  required
                />
                <input
                  className={field}
                  name="description"
                  aria-label="Description"
                  placeholder="Description"
                />
                <input
                  className={field}
                  name="schedule"
                  aria-label="Schedule"
                  type="datetime-local"
                />
                <input
                  className={field}
                  name="max"
                  aria-label="Maximum marks"
                  type="number"
                  min="1"
                  defaultValue="100"
                  required
                />
                <input
                  className={field}
                  name="qualification_limit"
                  aria-label="Maximum qualifying entries"
                  placeholder="Qualifying places"
                  type="number"
                  min="1"
                />
                <input
                  className={field}
                  name="qualification_min_score"
                  aria-label="Minimum qualifying score"
                  placeholder="Minimum qualifying score"
                  type="number"
                  min="0"
                  step="any"
                />
                <button className={button} disabled={busy}>
                  Save round
                </button>
              </form>
              <form
                className="flex flex-wrap gap-2"
                onSubmit={(e) => {
                  e.preventDefault();
                  const values = new FormData(e.currentTarget);
                  const score = values.get("score");
                  void act(score === "" ? "entry" : "score", {
                    round_id: round,
                    registration_id: values.get("entry"),
                    score: score === "" ? null : score,
                    feedback: values.get("feedback"),
                  });
                }}
              >
                <select
                  className={field}
                  aria-label="Scoring round"
                  value={round}
                  onChange={(e) => setRound(e.target.value)}
                  required
                >
                  <option value="">Select round</option>
                  {data.rounds
                    .filter((item) => item.status !== "completed")
                    .map((item) => (
                      <option value={item.id} key={item.id}>
                        {item.title}
                      </option>
                    ))}
                </select>
                <select className={field} aria-label="Scoring participant" name="entry" required>
                  <option value="">Select participant</option>
                  {entries.map((item) => (
                    <option key={item.id} value={item.id}>
                      {item.name}
                      {item.team ? ` · ${item.team}` : ""}
                    </option>
                  ))}
                </select>
                <input
                  className={field}
                  name="score"
                  type="number"
                  min="0"
                  step="any"
                  aria-label="Score"
                  placeholder="Score (optional to assign)"
                />
                <input
                  className={field}
                  name="feedback"
                  aria-label="Feedback"
                  placeholder="Feedback"
                />
                <button className={button} disabled={busy || !round}>
                  Save entry
                </button>
              </form>
              <button
                className={button}
                disabled={busy || !round}
                onClick={() => void act("publish", { round_id: round })}
              >
                Publish selected round
              </button>
            </>
          )}
        </>
      )}
      {data && (!staff || mode === "rounds" || mode === "all") && (
        <div className="space-y-3">
          <h2 className="font-bold">Rounds and leaderboard</h2>
          {!data.rounds.length && <p>No rounds scheduled.</p>}
          {data.rounds.map((item) => (
            <div key={item.id}>
              <h3 className="font-semibold">
                {item.title} · {item.max_marks} marks
                {data.qualified_rounds?.includes(item.id) && " · You qualified"}
              </h3>
              {item.scheduled_at && <p>{new Date(item.scheduled_at).toLocaleString()}</p>}
              {data.scores
                .filter((score) => score.round_id === item.id)
                .map((score, index) => (
                  <p key={index}>
                    {score.rank ? `#${score.rank} · ` : ""}
                    {score.name ??
                      entries.find((entry) => entry.id === score.registration_id)?.name}{" "}
                    · {score.score ?? "Awaiting score"}
                  </p>
                ))}
            </div>
          ))}
        </div>
      )}
    </section>
  );
}

import { useEffect, useRef, useState, type FormEvent } from "react";
import { Award, ClipboardList, ListOrdered, QrCode, Trophy, Users } from "lucide-react";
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
const card = "min-w-0 space-y-4 rounded-2xl border border-zinc-200 bg-white p-4 shadow-sm sm:p-6";
const adminField =
  "w-full min-w-0 rounded-xl border border-zinc-300 bg-white px-3 py-2.5 text-sm focus:border-violet-500 focus:outline-none focus:ring-2 focus:ring-violet-200";
const secondary =
  "rounded-lg border border-violet-200 px-3 py-2 text-sm font-semibold text-violet-800 hover:bg-violet-50 disabled:opacity-50";

function OperationTitle({
  icon: Icon,
  title,
  description,
}: {
  icon: typeof Users;
  title: string;
  description: string;
}) {
  return (
    <div className="flex items-start gap-3">
      <span className="rounded-xl bg-violet-50 p-2.5 text-violet-700">
        <Icon className="h-5 w-5" aria-hidden />
      </span>
      <div>
        <h3 className="font-bold leading-tight text-zinc-900">{title}</h3>
        <p className="mt-1 text-sm text-zinc-600">{description}</p>
      </div>
    </div>
  );
}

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

  const checkIn = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    void act("check_in", { code });
  };
  const saveRound = (e: FormEvent<HTMLFormElement>) => {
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
  };
  const saveScore = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const values = new FormData(e.currentTarget);
    const score = values.get("score");
    void act(score === "" ? "entry" : "score", {
      round_id: round,
      registration_id: values.get("entry"),
      score: score === "" ? null : score,
      feedback: values.get("feedback"),
    });
  };

  const openRounds = data?.rounds.filter((item) => item.status !== "completed") ?? [];
  const roundEditor = data && (
    <div className="grid items-start gap-5 xl:grid-cols-2">
      <section className={card}>
        <OperationTitle
          icon={ListOrdered}
          title="Competition Rounds"
          description="Create a round or select an unpublished round to update."
        />
        <form
          className="grid gap-3 sm:grid-cols-2"
          aria-label="Create or edit round"
          onSubmit={saveRound}
        >
          <label className="space-y-1 text-sm font-semibold sm:col-span-2">
            Create or edit round
            <select className={adminField} name="edit">
              <option value="">Create new round</option>
              {openRounds.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.title}
                </option>
              ))}
            </select>
          </label>
          <label className="space-y-1 text-sm font-semibold sm:col-span-2">
            Round title
            <input className={adminField} name="title" required />
          </label>
          <label className="space-y-1 text-sm font-semibold sm:col-span-2">
            Description
            <input className={adminField} name="description" />
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Scheduled date and time
            <input className={adminField} name="schedule" type="datetime-local" />
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Maximum marks
            <input
              className={adminField}
              name="max"
              type="number"
              min="1"
              defaultValue="100"
              required
            />
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Qualifying places
            <input
              className={adminField}
              name="qualification_limit"
              type="number"
              min="1"
              placeholder="Optional"
            />
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Minimum qualifying score
            <input
              className={adminField}
              name="qualification_min_score"
              type="number"
              min="0"
              step="any"
              placeholder="Optional"
            />
          </label>
          <div className="sm:col-span-2">
            <button className={button} disabled={busy}>
              Save Round
            </button>
          </div>
        </form>
      </section>

      <section className={card}>
        <OperationTitle
          icon={ClipboardList}
          title="Scoring"
          description="Select a round and an entry to record marks and feedback."
        />
        <form className="grid gap-3 sm:grid-cols-2" aria-label="Save score" onSubmit={saveScore}>
          <label className="space-y-1 text-sm font-semibold">
            Select round
            <select
              className={adminField}
              value={round}
              onChange={(e) => setRound(e.target.value)}
              required
            >
              <option value="">Select round</option>
              {openRounds.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.title}
                </option>
              ))}
            </select>
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Select participant or team
            <select className={adminField} name="entry" required>
              <option value="">Select entry</option>
              {entries.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.name}
                  {item.team ? ` · ${item.team}` : ""}
                </option>
              ))}
            </select>
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Score
            <input
              className={adminField}
              name="score"
              type="number"
              min="0"
              step="any"
              placeholder="Leave blank to assign only"
            />
          </label>
          <label className="space-y-1 text-sm font-semibold">
            Feedback
            <input className={adminField} name="feedback" placeholder="Optional" />
          </label>
          <div className="sm:col-span-2">
            <button className={button} disabled={busy || !round}>
              Save Score
            </button>
          </div>
        </form>
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-violet-100 bg-violet-50/70 p-4">
          <div>
            <p className="text-sm font-semibold">Publish results</p>
            <p className="text-xs text-zinc-600">
              Make results for the selected round visible on the public leaderboard.
            </p>
          </div>
          <button
            type="button"
            className={secondary}
            disabled={busy || !round}
            onClick={() => void act("publish", { round_id: round })}
          >
            Publish Round
          </button>
        </div>
      </section>
    </div>
  );
  const leaderboard = data && (
    <section className={card}>
      <OperationTitle
        icon={Trophy}
        title="Leaderboard"
        description="Review scores and publication status for each round."
      />
      {data.rounds.length === 0 && <p className="text-sm text-zinc-600">No rounds scheduled.</p>}
      <div className="grid gap-4 lg:grid-cols-2">
        {data.rounds.map((item) => {
          const published = item.status === "completed";
          const scores = data.scores.filter((score) => score.round_id === item.id);
          return (
            <article
              key={item.id}
              className="min-w-0 overflow-hidden rounded-xl border border-zinc-200"
            >
              <header className="flex flex-wrap items-start justify-between gap-2 bg-zinc-50 p-3">
                <div>
                  <h4 className="font-semibold">{item.title}</h4>
                  <p className="text-xs text-zinc-600">
                    {item.max_marks} marks
                    {item.scheduled_at ? ` · ${new Date(item.scheduled_at).toLocaleString()}` : ""}
                  </p>
                </div>
                <span
                  className={`rounded-full px-2.5 py-1 text-xs font-semibold ${published ? "bg-emerald-50 text-emerald-800" : "bg-zinc-200 text-zinc-700"}`}
                >
                  {published ? "Published" : "Unpublished"}
                </span>
              </header>
              {scores.length === 0 ? (
                <p className="p-3 text-sm text-zinc-600">No entries scored yet.</p>
              ) : (
                <table className="w-full text-left text-sm">
                  <thead className="text-xs text-zinc-600">
                    <tr>
                      <th className="px-3 py-2" scope="col">
                        Rank
                      </th>
                      <th className="px-3 py-2" scope="col">
                        Participant / team
                      </th>
                      <th className="px-3 py-2 text-right" scope="col">
                        Score
                      </th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-zinc-100">
                    {scores.map((score, index) => {
                      const entry = entries.find((row) => row.id === score.registration_id);
                      return (
                        <tr key={score.registration_id ?? index}>
                          <td className="px-3 py-2 font-semibold text-violet-700">
                            {score.rank ? `#${score.rank}` : "—"}
                          </td>
                          <td className="break-words px-3 py-2">
                            {score.name ?? entry?.name ?? "Participant"}
                            {entry?.team && (
                              <span className="block text-xs text-zinc-600">{entry.team}</span>
                            )}
                          </td>
                          <td className="px-3 py-2 text-right tabular-nums">
                            {score.score == null
                              ? "Awaiting score"
                              : `${score.score} / ${item.max_marks}`}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              )}
            </article>
          );
        })}
      </div>
    </section>
  );
  if (mode === "all") {
    return (
      <section className="space-y-5 text-zinc-900" aria-labelledby="event-operations-heading">
        <header>
          <h2 id="event-operations-heading" className="text-2xl font-extrabold tracking-tight">
            Event Operations
          </h2>
          <p className="mt-1 text-sm text-zinc-600">
            Manage check-in, competition rounds, results and certificates for this event.
          </p>
        </header>
        {message && (
          <p
            role="status"
            className="rounded-xl border border-violet-100 bg-violet-50 p-3 text-sm text-violet-950"
          >
            {message}
          </p>
        )}
        {!data && !message && (
          <p role="status" className={card}>
            Loading event data…
          </p>
        )}
        {data && (
          <>
            <dl className="grid gap-3 sm:grid-cols-3">
              {[
                { label: "Confirmed", count: entries.length, icon: Users },
                {
                  label: "Checked In",
                  count: entries.filter((entry) => entry.checked_in).length,
                  icon: QrCode,
                },
                {
                  label: "Certificates",
                  count: entries.filter((entry) => entry.certificate).length,
                  icon: Award,
                },
              ].map(({ label, count, icon: Icon }) => (
                <div
                  key={label}
                  className="flex items-center justify-between rounded-2xl border border-zinc-200 bg-white p-4 shadow-sm"
                >
                  <div>
                    <dt className="text-sm font-medium text-zinc-600">{label}</dt>
                    <dd className="mt-1 text-2xl font-bold tabular-nums">{count}</dd>
                  </div>
                  <Icon className="h-5 w-5 text-violet-700" aria-hidden />
                </div>
              ))}
            </dl>

            <section className={card}>
              <OperationTitle
                icon={QrCode}
                title="Attendance Management"
                description="Organizers handle check-in in their event workspace. Monitor attendance totals above and individual status below."
              />
            </section>

            <section className={card}>
              <OperationTitle
                icon={Users}
                title="Participants"
                description="Monitor confirmed registrations and attendance. Eligible certificates are issued when the event is completed."
              />
              <div className="flex flex-wrap items-end gap-2">
                <label className="min-w-0 flex-1 basis-52 text-sm font-semibold">
                  Search registrations
                  <input
                    className={`${adminField} mt-1`}
                    placeholder="Name, team or reference"
                    value={search}
                    onChange={(e) => setSearch(e.target.value)}
                  />
                </label>
                <button type="button" className={secondary} onClick={exportCsv}>
                  Export CSV
                </button>
              </div>
              {visible.length === 0 ? (
                <p className="rounded-xl bg-zinc-50 p-4 text-sm text-zinc-600">
                  No matching registrations.
                </p>
              ) : (
                <ul className="divide-y divide-zinc-200 rounded-xl border border-zinc-200">
                  {visible.map((entry) => (
                    <li
                      key={entry.id}
                      className="grid min-w-0 gap-3 p-3 text-sm sm:grid-cols-3 sm:items-center"
                    >
                      <div className="min-w-0">
                        <p className="font-semibold">{entry.name}</p>
                        <p className="break-words text-zinc-600">
                          {entry.team ? `Team: ${entry.team}` : "Individual"}
                        </p>
                        <p className="break-all font-mono text-xs text-zinc-600">
                          {entry.reference ?? "No reference"}
                        </p>
                      </div>
                      <div>
                        <span
                          className={`rounded-full px-2.5 py-1 text-xs font-semibold ${entry.checked_in ? "bg-emerald-50 text-emerald-800" : "bg-zinc-100 text-zinc-700"}`}
                        >
                          {entry.checked_in ? "Checked in" : "Not checked in"}
                        </span>
                        {entry.checked_in && (
                          <p className="mt-1 text-xs text-zinc-600">
                            {new Date(entry.checked_in).toLocaleString()}
                          </p>
                        )}
                      </div>
                      <div>
                        {entry.certificate ? (
                          <a
                            className="font-semibold text-violet-700 underline"
                            href={`/certificate/${entry.certificate}`}
                          >
                            View issued certificate
                          </a>
                        ) : (
                          <span className="text-zinc-600">
                            {entry.checked_in ? "Pending automatic issuance" : "Check-in required"}
                          </span>
                        )}
                      </div>
                    </li>
                  ))}
                </ul>
              )}
            </section>

            {leaderboard}
          </>
        )}
      </section>
    );
  }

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
          {mode === "attendance" && (
            <section className={card}>
              <OperationTitle
                icon={QrCode}
                title="Attendance Management"
                description="Scan a participant’s pass or enter their registration reference."
              />
              <div className="grid gap-4 lg:grid-cols-2">
                <div className="space-y-2 rounded-xl border border-violet-100 bg-violet-50/70 p-4">
                  <p className="text-sm font-semibold">Camera check-in</p>
                  <button type="button" className={button} onClick={() => setCamera(!camera)}>
                    {camera ? "Stop camera" : "Scan QR"}
                  </button>
                  {camera && (
                    <video ref={video} muted playsInline className="max-h-72 w-full rounded-lg" />
                  )}
                </div>
                <form
                  onSubmit={checkIn}
                  className="space-y-2 rounded-xl border border-zinc-200 p-4"
                >
                  <label htmlFor="operations-check-in" className="text-sm font-semibold">
                    Registration reference or pass token
                  </label>
                  <div className="flex flex-wrap gap-2 sm:flex-nowrap">
                    <input
                      id="operations-check-in"
                      className={adminField}
                      placeholder="Enter reference or token"
                      value={code}
                      onChange={(e) => setCode(e.target.value)}
                      required
                    />
                    <button className={`${button} shrink-0`} disabled={busy}>
                      Check In
                    </button>
                  </div>
                </form>
              </div>
            </section>
          )}
          {(mode === "participants" || mode === "attendance" || mode === "certificates") && (
            <section className={card}>
              <OperationTitle
                icon={mode === "certificates" ? Award : Users}
                title={mode === "certificates" ? "Participant Certificates" : "Participant Status"}
                description={
                  mode === "certificates"
                    ? "Checked-in participants receive certificates automatically when the event is completed."
                    : "Review confirmed registrations and recorded check-ins."
                }
              />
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
              </div>
              {visible.length === 0 && <p>No matching registrations.</p>}
              <ul className="divide-y divide-zinc-200">
                {visible.map((entry) => (
                  <li className="grid gap-2 py-3 text-sm sm:grid-cols-3" key={entry.id}>
                    <div className="min-w-0">
                      <p className="font-semibold">{entry.name}</p>
                      <p className="text-zinc-600">{entry.team ?? "Individual"}</p>
                      <p className="break-all font-mono text-xs text-zinc-600">
                        {entry.reference ?? "No reference"}
                      </p>
                    </div>
                    <div>
                      <span
                        className={`rounded-full px-2 py-1 text-xs font-semibold ${entry.checked_in ? "bg-emerald-50 text-emerald-800" : "bg-zinc-100 text-zinc-700"}`}
                      >
                        {entry.checked_in ? "Checked in" : "Not checked in"}
                      </span>
                      {entry.checked_in && (
                        <p className="mt-1 text-xs text-zinc-600">
                          {new Date(entry.checked_in).toLocaleString()}
                        </p>
                      )}
                    </div>
                    {entry.certificate ? (
                      <a
                        className="font-semibold text-violet-700 underline"
                        href={`/certificate/${entry.certificate}`}
                      >
                        View certificate
                      </a>
                    ) : (
                      <span className="text-zinc-600">
                        {entry.checked_in
                          ? "Pending automatic issuance"
                          : "Check-in required for certificate"}
                      </span>
                    )}
                  </li>
                ))}
              </ul>
            </section>
          )}
          {mode === "rounds" && (
            <>
              {roundEditor}
              {leaderboard}
            </>
          )}
        </>
      )}
      {data && !staff && (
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

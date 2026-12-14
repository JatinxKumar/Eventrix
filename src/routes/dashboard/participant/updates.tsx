import { createFileRoute, Link } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { getSupabaseClient } from "../../../lib/supabaseClient";
import { useAuth } from "../../../lib/AuthProvider";

export const Route = createFileRoute("/dashboard/participant/updates")({ component: Updates });

interface Update {
  id: string;
  events: { title: string } | null;
  results: { published_at: string }[];
  attendance: { checked_in_at: string | null }[] | { checked_in_at: string | null } | null;
  certificates: { certificate_number: string }[] | { certificate_number: string } | null;
}

function Updates() {
  const { user } = useAuth();
  const [rows, setRows] = useState<Update[]>([]);
  const [message, setMessage] = useState("Loading updates…");
  useEffect(() => {
    if (!user) return;
    let active = true;
    let loading = false;
    const refresh = async () => {
      if (loading) return;
      loading = true;
      const { data, error } = await getSupabaseClient()
        .from("registrations")
        .select(
          "id, events(title), results(published_at), attendance(checked_in_at), certificates(certificate_number)",
        )
        .eq("participant_id", user.id)
        .order("registered_at", { ascending: false });
      loading = false;
      if (!active) return;
      if (error) setMessage(error.message);
      else {
        setRows((data ?? []) as unknown as Update[]);
        setMessage("");
      }
    };
    void refresh();
    window.addEventListener("focus", refresh);
    const timer = window.setInterval(() => {
      if (!document.hidden) void refresh();
    }, 5000);
    return () => {
      active = false;
      window.clearInterval(timer);
      window.removeEventListener("focus", refresh);
    };
  }, [user]);
  const updates = rows.flatMap((row) => {
    const attendance = Array.isArray(row.attendance)
      ? row.attendance
      : row.attendance
        ? [row.attendance]
        : [];
    const certificates = Array.isArray(row.certificates)
      ? row.certificates
      : row.certificates
        ? [row.certificates]
        : [];
    return attendance.some((item) => item.checked_in_at) ||
      row.results.length ||
      certificates.length
      ? [{ ...row, attendance, certificates }]
      : [];
  });
  return (
    <section className="space-y-4">
      <h1 className="text-2xl font-bold">Updates and certificates</h1>
      {message && <p role="status">{message}</p>}
      {!message && !updates.length && <p>No check-ins, published scores or certificates yet.</p>}
      {updates.map((row) => (
        <article key={row.id} className="rounded-xl border bg-white p-4">
          <h2 className="font-semibold">{row.events?.title ?? "Event registration"}</h2>
          {row.attendance.some((item) => item.checked_in_at) && <p>Attendance recorded</p>}
          {!!row.results.length && (
            <Link
              to="/dashboard/participant/registrations/$registrationId"
              params={{ registrationId: row.id }}
              className="block underline"
            >
              View published scores
            </Link>
          )}
          {row.certificates.map((item) => (
            <Link
              key={item.certificate_number}
              to="/certificate/$certificateId"
              params={{ certificateId: item.certificate_number }}
              className="block underline"
            >
              Get certificate
            </Link>
          ))}
        </article>
      ))}
    </section>
  );
}

import { createFileRoute, Link } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { getSupabaseClient } from "../../../lib/supabaseClient";

type Count = { label: string; total: number };
interface Analytics {
  categories: Count[];
  trend: Count[];
  events: {
    id: string;
    title: string;
    status: string;
    registered: number;
    attended: number;
    certificates: number;
  }[];
}
export const Route = createFileRoute("/dashboard/admin/analytics")({ component: AnalyticsPage });

function AnalyticsPage() {
  const [data, setData] = useState<Analytics>();
  const [error, setError] = useState("");
  useEffect(() => {
    let active = true;
    void getSupabaseClient()
      .rpc("admin_event_analytics")
      .then((result) => {
        if (!active) return;
        if (result.error || !result.data)
          setError(result.error?.message ?? "Analytics unavailable.");
        else setData(result.data);
      });
    return () => {
      active = false;
    };
  }, []);
  if (error || !data) return <p role="status">{error || "Loading analytics…"}</p>;
  const totals = data.events.reduce(
    (sum, event) => ({
      registered: sum.registered + event.registered,
      attended: sum.attended + event.attended,
      certificates: sum.certificates + event.certificates,
    }),
    { registered: 0, attended: 0, certificates: 0 },
  );
  const percent = (count: number, total: number) =>
    total ? Math.round((100 * count) / total) + "%" : "—";
  return (
    <section className="space-y-5">
      <h1 className="text-2xl font-bold">Event analytics</h1>
      <p>
        {data.events.length} events · {totals.registered} confirmed registrations ·{" "}
        {percent(totals.attended, totals.registered)} attendance · {totals.certificates}{" "}
        certificates
      </p>
      <div className="grid gap-4 lg:grid-cols-2">
        <Chart title="Registration activity · Last 30 days" data={data.trend} />
        <Chart title="Events by category" data={data.categories} />
      </div>
      <div className="overflow-x-auto rounded-xl border bg-white p-4">
        <table className="w-full text-left">
          <thead>
            <tr>
              {["Event", "Status", "Registered", "Checked in", "Attendance", "Certificates"].map(
                (name) => (
                  <th key={name} className="p-2">
                    {name}
                  </th>
                ),
              )}
            </tr>
          </thead>
          <tbody>
            {data.events.map((item) => (
              <tr key={item.id} className="border-t">
                <td className="p-2">
                  <Link
                    className="underline"
                    to="/dashboard/admin/events/$eventId"
                    params={{ eventId: item.id }}
                  >
                    {item.title}
                  </Link>
                </td>
                <td>{item.status}</td>
                <td>{item.registered}</td>
                <td>{item.attended}</td>
                <td>{percent(item.attended, item.registered)}</td>
                <td>{item.certificates}</td>
              </tr>
            ))}
          </tbody>
        </table>
        {!data.events.length && <p>No events yet.</p>}
      </div>
    </section>
  );
}

function Chart({ title, data }: { title: string; data: Count[] }) {
  const max = Math.max(1, ...data.map((item) => item.total));
  return (
    <section className="rounded-xl border bg-white p-4">
      <h2 className="font-bold">{title}</h2>
      <ul className="mt-3 max-h-72 space-y-1 overflow-auto">
        {data.map((item) => (
          <li
            key={item.label}
            className="grid grid-cols-[8rem_1fr_2rem] items-center gap-2 text-sm"
          >
            <span>{item.label}</span>
            <meter
              className="w-full"
              aria-label={item.label}
              min={0}
              max={max}
              value={item.total}
            />
            <span>{item.total}</span>
          </li>
        ))}
      </ul>
      {!data.length && <p>No data yet.</p>}
    </section>
  );
}

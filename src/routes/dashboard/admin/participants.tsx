import { createFileRoute, Link } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { getSupabaseClient } from "../../../lib/supabaseClient";

export const Route = createFileRoute("/dashboard/admin/participants")({ component: Participants });

interface Participant {
  id: string;
  full_name: string;
  email: string;
}

function Participants() {
  const [rows, setRows] = useState<Participant[]>([]);
  const [query, setQuery] = useState("");
  const [page, setPage] = useState(0);
  const [total, setTotal] = useState(0);
  const [message, setMessage] = useState("Loading participants…");
  useEffect(() => {
    let active = true;
    const load = async () => {
      setMessage("Loading participants…");
      let request = getSupabaseClient()
        .from("profiles")
        .select("id,full_name,email", { count: "exact" })
        .eq("role", "participant");
      if (query.trim()) request = request.ilike("full_name", `%${query.trim()}%`);
      const { data, count, error } = await request
        .order("full_name")
        .order("id")
        .range(page * 25, page * 25 + 24);
      if (!active) return;
      setRows(error ? [] : (data ?? []));
      setTotal(count ?? 0);
      setMessage(error?.message ?? (data?.length ? "" : "No matching participants."));
    };
    const timer = window.setTimeout(load, 200);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [query, page]);
  return (
    <section className="space-y-4">
      <h1 className="text-2xl font-bold">Participants</h1>
      <Link to="/dashboard/admin/organizers" className="underline">
        Manage organizer promotions
      </Link>
      <label className="block">
        Search by name{" "}
        <input
          className="rounded border p-2"
          value={query}
          onChange={(event) => {
            setQuery(event.target.value);
            setPage(0);
          }}
        />
      </label>
      {message && <p role="status">{message}</p>}
      <ul className="divide-y rounded-xl border bg-white">
        {rows.map((row) => (
          <li key={row.id} className="p-3">
            <strong>{row.full_name}</strong> <span className="break-all">{row.email}</span>
          </li>
        ))}
      </ul>
      <div className="flex gap-4">
        <button disabled={page === 0} onClick={() => setPage(page - 1)}>
          Previous
        </button>
        <span>{total} participants</span>
        <button disabled={(page + 1) * 25 >= total} onClick={() => setPage(page + 1)}>
          Next
        </button>
      </div>
    </section>
  );
}

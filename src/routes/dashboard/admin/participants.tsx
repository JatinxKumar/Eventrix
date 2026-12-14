import { createFileRoute, Link } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { ArrowRight, Search, Users } from "lucide-react";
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
    <section className="space-y-5">
      <header className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-extrabold tracking-tight sm:text-3xl">Participants</h1>
          <p className="mt-1 text-sm text-zinc-600">Browse and search participant accounts.</p>
        </div>
        <Link
          to="/dashboard/admin/organizers"
          className="inline-flex items-center gap-2 rounded-full border border-violet-200 bg-white px-4 py-2 text-sm font-semibold text-violet-800 hover:bg-violet-50"
        >
          Manage organizer promotions <ArrowRight className="h-4 w-4" aria-hidden />
        </Link>
      </header>
      <div className="overflow-hidden rounded-2xl border border-zinc-200 bg-white shadow-sm">
        <label className="block border-b border-zinc-200 p-4 text-sm font-semibold sm:p-5">
          Search by name
          <div className="relative mt-1.5 max-w-sm">
            <Search
              className="pointer-events-none absolute left-3 top-3 h-4 w-4 text-zinc-500"
              aria-hidden
            />
            <input
              type="search"
              placeholder="Enter a participant name"
              className="w-full rounded-xl border border-zinc-300 bg-zinc-50 py-2.5 pl-9 pr-3 font-normal outline-none focus:border-violet-500 focus:ring-2 focus:ring-violet-200"
              value={query}
              onChange={(event) => {
                setQuery(event.target.value);
                setPage(0);
              }}
            />
          </div>
        </label>
        {message && (
          <p role="status" className="px-5 py-4 text-sm text-zinc-600">
            {message}
          </p>
        )}
        {rows.length > 0 && (
          <div className="hidden grid-cols-2 gap-4 bg-zinc-50 px-5 py-2 text-xs font-semibold text-zinc-600 sm:grid">
            <span>Participant</span>
            <span>Email address</span>
          </div>
        )}
        <ul className="divide-y divide-zinc-200">
          {rows.map((row) => (
            <li
              key={row.id}
              className="grid gap-1 px-5 py-3 text-sm sm:grid-cols-2 sm:items-center sm:gap-4"
            >
              <strong className="flex items-center gap-2">
                <Users className="h-4 w-4 shrink-0 text-violet-700" aria-hidden />
                {row.full_name || "Unnamed participant"}
              </strong>
              <span className="break-all text-zinc-600">{row.email}</span>
            </li>
          ))}
        </ul>
        <div className="flex flex-wrap items-center justify-between gap-2 border-t border-zinc-200 p-4 text-sm">
          <span className="text-zinc-600">
            {total} {total === 1 ? "participant" : "participants"}
          </span>
          <div className="flex gap-2">
            <button
              className="rounded-lg border border-zinc-300 px-3 py-1.5 font-semibold disabled:opacity-40"
              disabled={page === 0}
              onClick={() => setPage(page - 1)}
            >
              Previous
            </button>
            <button
              className="rounded-lg border border-zinc-300 px-3 py-1.5 font-semibold disabled:opacity-40"
              disabled={(page + 1) * 25 >= total}
              onClick={() => setPage(page + 1)}
            >
              Next
            </button>
          </div>
        </div>
      </div>
    </section>
  );
}

import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { toast } from "sonner";
import { useAuth } from "../../../lib/AuthProvider";
import { getSupabaseClient } from "../../../lib/supabaseClient";

export const Route = createFileRoute("/dashboard/admin/settings")({ component: SettingsPage });

function SettingsPage() {
  const { user, profile, retryAuth } = useAuth();
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [collapsed, setCollapsed] = useState(false);
  useEffect(() => {
    setCollapsed(localStorage.getItem("eventrix.sidebar.collapsed") === "true");
  }, []);
  return (
    <section className="max-w-xl space-y-4">
      <h1 className="text-2xl font-bold">Settings</h1>
      {message && <p role="status">{message}</p>}
      <form
        className="grid gap-3 rounded-xl border bg-white p-4"
        onSubmit={async (event) => {
          event.preventDefault();
          if (!user || busy) return;
          const name = String(new FormData(event.currentTarget).get("name") ?? "").trim();
          if (!name) {
            setMessage("Enter a display name.");
            return;
          }
          setBusy(true);
          try {
            const { data, error } = await getSupabaseClient()
              .from("profiles")
              .update({ full_name: name })
              .eq("id", user.id)
              .select("id")
              .maybeSingle();
            if (error || !data) setMessage(error?.message ?? "No profile was updated.");
            else {
              toast.success("Account information saved.");
              await retryAuth();
            }
          } finally {
            setBusy(false);
          }
        }}
      >
        <h2 className="font-bold">Account</h2>
        <p>
          {user?.email} · {profile?.role}
        </p>
        <label>
          Display name{" "}
          <input
            className="block rounded border p-2"
            name="name"
            defaultValue={profile?.full_name ?? ""}
            required
          />
        </label>
        <button disabled={busy} className="rounded bg-violet-700 p-2 text-white">
          Save account
        </button>
      </form>
      <form
        className="grid gap-3 rounded-xl border bg-white p-4"
        onSubmit={async (event) => {
          event.preventDefault();
          if (busy) return;
          const form = event.currentTarget;
          const values = new FormData(form);
          const password = String(values.get("password") ?? "");
          if (password.length < 8 || password !== values.get("confirm")) {
            setMessage("Passwords must match and contain at least eight characters.");
            return;
          }
          setBusy(true);
          try {
            const { error } = await getSupabaseClient().auth.updateUser({ password });
            setMessage(error?.message ?? "Password updated.");
            if (!error) form.reset();
          } finally {
            setBusy(false);
          }
        }}
      >
        <h2 className="font-bold">Password</h2>
        <label>
          New password{" "}
          <input
            className="block rounded border p-2"
            name="password"
            type="password"
            autoComplete="new-password"
            minLength={8}
            required
          />
        </label>
        <label>
          Confirm password{" "}
          <input
            className="block rounded border p-2"
            name="confirm"
            type="password"
            autoComplete="new-password"
            minLength={8}
            required
          />
        </label>
        <button disabled={busy} className="rounded bg-violet-700 p-2 text-white">
          Change password
        </button>
      </form>
      <label className="flex gap-2 rounded-xl border bg-white p-4">
        <input
          type="checkbox"
          checked={collapsed}
          onChange={(event) => {
            const value = event.target.checked;
            localStorage.setItem("eventrix.sidebar.collapsed", String(value));
            window.dispatchEvent(new Event("eventrix:sidebar"));
            setCollapsed(value);
          }}
        />
        Collapse the desktop sidebar on this device
      </label>
    </section>
  );
}

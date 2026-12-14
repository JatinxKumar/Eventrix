import { createFileRoute, Link } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { useAuth } from "../lib/AuthProvider";
import { getSupabaseClient, isSupabaseConfigured } from "../lib/supabaseClient";

export const Route = createFileRoute("/reset-password")({ component: ResetPassword });

function ResetPassword() {
  const { resetPassword } = useAuth();
  const [recovery, setRecovery] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  useEffect(() => {
    if (!isSupabaseConfigured) return;
    const { data } = getSupabaseClient().auth.onAuthStateChange((event, session) => {
      if (event === "PASSWORD_RECOVERY" && session) setRecovery(true);
    });
    return () => data.subscription.unsubscribe();
  }, []);
  return (
    <main className="mx-auto max-w-md space-y-4 p-8">
      <h1 className="text-3xl font-bold">Reset password</h1>
      <form
        className="grid gap-3"
        onSubmit={async (event) => {
          event.preventDefault();
          const value = String(new FormData(event.currentTarget).get("value") ?? "");
          setBusy(true);
          try {
            if (recovery) {
              const { error } = await getSupabaseClient().auth.updateUser({ password: value });
              if (error) throw error;
              setRecovery(false);
              setMessage("Password updated. You can return to sign in.");
            } else {
              await resetPassword(value.trim());
              setMessage("If that address has an account, check its inbox for a reset link.");
            }
          } catch (error) {
            setMessage(error instanceof Error ? error.message : "Password recovery failed.");
          } finally {
            setBusy(false);
          }
        }}
      >
        <label>
          {recovery ? "New password" : "Email"}
          <input
            className="block w-full rounded border p-2"
            name="value"
            type={recovery ? "password" : "email"}
            minLength={recovery ? 8 : undefined}
            required
          />
        </label>
        <button className="rounded bg-violet-700 p-2 text-white" disabled={busy}>
          {recovery ? "Save new password" : "Send reset link"}
        </button>
      </form>
      {message && <p role="status">{message}</p>}
      <Link to="/login" className="underline">
        Back to login
      </Link>
    </main>
  );
}

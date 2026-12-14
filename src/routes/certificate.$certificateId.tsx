import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { getSupabaseClient } from "../lib/supabaseClient";
import { downloadCertificate } from "../lib/certificatePdf";

interface Certificate {
  number: string;
  name: string;
  event: string;
  date: string;
  placement: number | null;
}

export const Route = createFileRoute("/certificate/$certificateId")({ component: CertificatePage });

function CertificatePage() {
  const { certificateId } = Route.useParams();
  const [certificate, setCertificate] = useState<Certificate>();
  const [message, setMessage] = useState("Verifying certificate…");
  useEffect(() => {
    let active = true;
    void getSupabaseClient()
      .rpc("verify_event_certificate", { certificate_key: certificateId })
      .then(({ data, error }) => {
        if (!active) return;
        if (error || !data) setMessage(error?.message ?? "Certificate unavailable.");
        else {
          setCertificate(data);
          setMessage("");
        }
      });
    return () => {
      active = false;
    };
  }, [certificateId]);
  if (!certificate)
    return (
      <p className="p-6" role="status">
        {message}
      </p>
    );
  return (
    <main className="mx-auto my-10 max-w-3xl rounded-xl border p-12 text-center print:my-0">
      <p className="font-bold">EVENTRIX · Verified certificate</p>
      <h1 className="my-8 text-4xl font-bold">
        {certificate.placement === 1 ? "Winner Certificate" : "Certificate of Participation"}
      </h1>
      <p className="text-3xl">{certificate.name}</p>
      <p>
        {certificate.event} · {new Date(certificate.date).toLocaleDateString()}
      </p>
      {certificate.placement && <p>Rank {certificate.placement}</p>}
      <p className="my-6 break-all text-sm">{certificate.number}</p>
      {message && <p role="status">{message}</p>}
      <button
        className="rounded-lg bg-violet-700 p-3 text-white print:hidden"
        onClick={() => {
          try {
            downloadCertificate(certificate, window.location.href);
          } catch (error) {
            setMessage(error instanceof Error ? error.message : "PDF download failed.");
          }
        }}
      >
        Download PDF
      </button>
    </main>
  );
}

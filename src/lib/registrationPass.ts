export function getPassToken(
  status: string,
  eventStatus: string | undefined,
  token: string | null,
) {
  return status === "confirmed" && (eventStatus === "published" || eventStatus === "ongoing")
    ? token || null
    : null;
}

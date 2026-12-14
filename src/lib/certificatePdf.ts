interface Certificate {
  number: string;
  name: string;
  event: string;
  date: string;
  placement: number | null;
}

export function downloadCertificate(certificate: Certificate, verificationUrl: string) {
  const page = document.createElement("canvas");
  page.width = 1684;
  page.height = 1190;
  const context = page.getContext("2d");
  if (!context) throw new Error("PDF rendering is unavailable in this browser.");
  context.fillStyle = "#ffffff";
  context.fillRect(0, 0, page.width, page.height);
  context.strokeStyle = "#7c3aed";
  context.lineWidth = 8;
  context.strokeRect(40, 40, 1604, 1110);
  context.textAlign = "center";
  context.fillStyle = "#18181b";
  const text = (value: string, y: number, font: string) => {
    context.font = font;
    context.fillText(value, page.width / 2, y, 1470);
  };
  text("EVENTRIX", 180, "bold 48px sans-serif");
  text(
    certificate.placement === 1 ? "Winner Certificate" : "Certificate of Participation",
    330,
    "bold 72px serif",
  );
  text(certificate.name, 520, "bold 68px serif");
  text(certificate.event, 650, "44px sans-serif");
  text(new Date(certificate.date).toLocaleDateString(), 730, "34px sans-serif");
  if (certificate.placement !== null)
    text("Rank " + certificate.placement, 800, "bold 34px sans-serif");
  text(certificate.number, 955, "28px monospace");
  text(verificationUrl, 1020, "23px sans-serif");

  const image = atob(page.toDataURL("image/jpeg", 0.95).split(",")[1] ?? "");
  const drawing = "q 842 0 0 595 0 0 cm /Certificate Do Q";
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 842 595] /Resources << /XObject << /Certificate 4 0 R >> >> /Contents 5 0 R >>",
    "<< /Type /XObject /Subtype /Image /Width 1684 /Height 1190 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length " +
      image.length +
      " >>\nstream\n" +
      image +
      "\nendstream",
    "<< /Length " + drawing.length + " >>\nstream\n" + drawing + "\nendstream",
  ];
  let pdf = "%PDF-1.4\n";
  const offsets = objects.map((object, index) => {
    const offset = pdf.length;
    pdf += index + 1 + " 0 obj\n" + object + "\nendobj\n";
    return offset;
  });
  const start = pdf.length;
  pdf += "xref\n0 6\n0000000000 65535 f \n";
  for (const offset of offsets) pdf += String(offset).padStart(10, "0") + " 00000 n \n";
  pdf += "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n" + start + "\n%%EOF\n";
  const bytes = Uint8Array.from(pdf, (character) => character.charCodeAt(0));
  const url = URL.createObjectURL(new Blob([bytes], { type: "application/pdf" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = "EVENTRIX-" + certificate.number + ".pdf";
  link.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1500);
}

import { useRef } from "react";
import { QRCodeCanvas } from "qrcode.react";

export function DownloadQr({ value, filename }: { value: string; filename: string }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  return (
    <div className="space-y-2 text-center">
      <QRCodeCanvas ref={canvas} value={value} size={140} marginSize={4} />
      <button
        type="button"
        className="text-xs text-violet-800 underline"
        onClick={() => {
          if (!canvas.current) return;
          const link = document.createElement("a");
          link.download = filename + ".png";
          link.href = canvas.current.toDataURL("image/png");
          link.click();
        }}
      >
        Download QR
      </button>
    </div>
  );
}

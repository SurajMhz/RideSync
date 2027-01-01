// Checks a ride invite and draws QR codes. Used by SharePage.jsx and AppScreens.jsx.

import qrcode from "qrcode-generator";

const code = /^[\w-]{22}$/;
const nearby = /^ridesync:\/\/nearby\/v2#([\w-]+={0,2})$/;

export function isLocal(host) {
  return /^(localhost|.*\.localhost|127(?:\.\d{1,3}){3}|0\.0\.0\.0|\[::1?\]|10\.0\.[23]\.2)$/.test(host);
}

export function readRideInvite(text) {
  const value = text.trim();
  if (value.length > 1800) return null;
  if (code.test(value)) {
    return { value, hint: "Scan in RideSync with both phones using the same group address." };
  }

  try {
    const nearbyData = nearby.exec(value)?.[1];
    if (nearbyData) {
      const data = JSON.parse(atob(nearbyData.replaceAll("-", "+").replaceAll("_", "/")));
      const key = field => typeof field === "string" && /^[\w-]{43}=$/.test(field);
      const id = field => typeof field === "string" && field.length > 0 && field.length <= 128;
      const identity = field => Array.isArray(field) && field.length === 2 && id(field[0]) && key(field[1]);
      if (Array.isArray(data) && data.length === 4 && id(data[0]) && identity(data[1]) &&
          (data[2] === null || identity(data[2])) && key(data[3])) {
        return { value, hint: "Use Scan ride QR in the app. Turn on Bluetooth and keep the phones close." };
      }
      return null;
    }
    if (!/^https?:\/\/[^/?#\s\\]+\/?#ride=[\w-]{22}$/.test(value)) return null;
    const url = new URL(value);
    if (url.username || url.password || isLocal(url.hostname)) return null;
    const privateNetwork = /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)\d{1,3}(\.\d{1,3}){1,2}$/.test(url.hostname);
    if (url.protocol === "http:" && !privateNetwork) return null;
    return { value: url.href, hint: "Scan to review the invitation before joining." };
  } catch {
    return null;
  }
}

function encode(value) {
  const code = qrcode(0, "M");
  code.addData(value);
  code.make();
  return { code, size: code.getModuleCount() };
}

// The same code as an SVG path, one unit per module, for the redrawn app
// screens in sections/AppScreens.jsx. Needs no canvas, so it also pre-renders.
export function qrPath(value) {
  const { code, size } = encode(value);
  let path = "";
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) if (code.isDark(y, x)) path += `M${x} ${y}h1v1h-1z`;
  }
  return { path, size };
}

export function makeQr(value) {
  const { code, size } = encode(value);
  const canvas = document.createElement("canvas");
  const scale = 10;
  // Four white modules around the symbol make both screen and PNG scans reliable.
  canvas.width = canvas.height = (size + 8) * scale;
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "#fff";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.fillStyle = "#000";
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      if (code.isDark(y, x)) ctx.fillRect((x + 4) * scale, (y + 4) * scale, scale, scale);
    }
  }
  return { url: canvas.toDataURL("image/png"), grid: size + 8 };
}

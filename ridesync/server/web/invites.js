// Invite links and the Share window with its QR code. Used by app.js.
// A link looks like http://address/#ride=CODE.

const $ = id => document.getElementById(id);
const dialog = $("shareDialog");
const link = $("shareLink");
const canvas = $("shareImage");
const status = $("shareStatus");
const codePattern = /^[a-zA-Z0-9_-]{1,96}$/;
const fragmentPattern = /^#ride=([a-zA-Z0-9_-]{1,96})$/;

// Codes belong to the server that created them. Never forward an invite
// copied from another server to the current one.
export function readInvite(value) {
  const text = value.trim();
  if (codePattern.test(text)) return text;
  if (/^https?:\/\//i.test(text) && !/\s/.test(text)) {
    let url;
    try { url = new URL(text); }
    catch { throw new Error("This invite link is incomplete. Ask your friend for a new one."); }
    const code = fragmentPattern.exec(url.hash)?.[1];
    if (code && url.pathname === "/" && !url.search && !url.username && !url.password) {
      if (url.origin !== location.origin) {
        throw new Error("This invite is for a different server. Open the original link in your browser to join.");
      }
      return code;
    }
  }
  throw new Error("Enter a valid RideSync invite code or link.");
}

// Fragments stay out of HTTP requests. Remove the code from the address bar
// before displaying the confirmation so refresh and link copying stay private.
export function takeInvite() {
  if (!location.hash.startsWith("#ride")) return null;
  const code = fragmentPattern.exec(location.hash)?.[1];
  history.replaceState(history.state, "", location.pathname + location.search);
  return code ?? "";
}

// True for addresses that only work on this computer. A phone could not open them.
function localOnly() {
  const host = location.hostname.replace(/\.$/, "");
  return host === "localhost" || host.endsWith(".localhost") ||
    /^127\./.test(host) || ["[::1]", "[::]", "0.0.0.0", "10.0.2.2"].includes(host);
}

function drawQr(encode, text) {
  const qr = encode(0, "M");
  qr.addData(text);
  qr.make();
  // A full four-module quiet zone on every side lets phone cameras find it.
  const count = qr.getModuleCount();
  const size = 16;
  canvas.width = canvas.height = (count + 8) * size;
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "#fff";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.fillStyle = "#000";
  for (let row = 0; row < count; row++) {
    for (let col = 0; col < count; col++) {
      if (qr.isDark(row, col)) ctx.fillRect((col + 4) * size, (row + 4) * size, size, size);
    }
  }
}

export async function showShare(code) {
  const title = code ? "Invite riders" : "Open on phone";
  $("shareTitle").textContent = title;
  status.textContent = "";
  $("shareDetails").hidden = true;
  dialog.showModal();

  if (localOnly()) {
    $("shareInfo").textContent = "Only this computer can reach the player. Run RideSync Wi-Fi.cmd on your PC, choose the network shared with your phones and open the printed address." +
      (code ? " Create a new ride there to share a QR invite." : " Then choose Open on phone.");
    return;
  }

  const url = location.origin + "/" + (code ? "#ride=" + code : "");
  link.value = url;
  $("shareInfo").textContent = code
    ? "Have friends scan with their camera, then tap Join ride. Anyone with this link can join. Share it privately."
    : "Scan with your phone camera to open the player. To listen together, create a ride and share its invite instead.";
  if (location.protocol === "http:") $("shareInfo").textContent += " Use the same trusted Wi-Fi.";
  $("shareDetails").hidden = false;
  $("nativeShare").hidden = !navigator.share;
  $("nativeShare").textContent = "Share link";
  $("nativeShare").onclick = () => share({ title: "RideSync", url });
  try {
    const { default: encode } = await import("./qrcode.mjs");
    if (!dialog.open || link.value !== url) return;
    drawQr(encode, url);
    canvas.hidden = $("saveQr").hidden = false;
    if (navigator.share && navigator.canShare) {
      canvas.toBlob(blob => {
        if (!blob || !dialog.open || link.value !== url) return;
        const files = [new File([blob], "ridesync-qr.png", { type: "image/png" })];
        if (navigator.canShare({ files })) {
          $("nativeShare").textContent = "Share QR";
          $("nativeShare").onclick = () => share({ files });
        }
      });
    }
  } catch {
    if (link.value === url) status.textContent = "The QR image is unavailable. Copy the link instead.";
  }
}

async function share(data) {
  try {
    await navigator.share(data);
  } catch (error) {
    if (error.name !== "AbortError") status.textContent = "Sharing is unavailable. Try copying the link.";
  }
}

$("saveQr").onclick = () => {
  const download = document.createElement("a");
  download.href = canvas.toDataURL("image/png");
  download.download = "ridesync-qr.png";
  download.click();
};
link.onclick = () => link.select();
$("copyLink").onclick = async () => {
  try {
    await navigator.clipboard.writeText(link.value);
    status.textContent = "Link copied.";
  } catch {
    link.focus();
    link.select();
    status.textContent = "Link selected. Use Copy to share it.";
  }
};
$("shareClose").onclick = () => dialog.close();
dialog.onclose = () => {
  link.value = "";
  canvas.width = 0;
  canvas.hidden = $("saveQr").hidden = true;
  $("nativeShare").onclick = null;
};

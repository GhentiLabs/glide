async function showTranscript() {
    const secret = location.hash.slice(1);
    if (!/^[\w-]{43}$/.test(secret)) throw new Error();
    const raw = atob(secret.replaceAll("-", "+").replaceAll("_", "/") + "=");
    const key = await crypto.subtle.importKey("raw", Uint8Array.from(raw, c => c.charCodeAt(0)), "AES-GCM", false, ["decrypt"]);
    const id = location.pathname.split("/").pop().toLowerCase();
    const response = await fetch("/s/" + id + "/data", {cache: "no-store", credentials: "omit", redirect: "error"});
    if (!response.ok) throw new Error();
    const envelope = new Uint8Array(await response.arrayBuffer());
    if (envelope[0] !== 1) throw new Error();
    const additionalData = new TextEncoder().encode("glide/v1/link/" + id);
    const bytes = await crypto.subtle.decrypt({name: "AES-GCM", iv: envelope.slice(1, 13), additionalData}, key, envelope.slice(13));
    const {title, date, text} = JSON.parse(new TextDecoder().decode(bytes));
    document.querySelector("h1").textContent = title;
    document.getElementById("status").textContent = date + "  ·  “You” refers to the person who recorded the meeting.";
    const article = document.querySelector("article");
    article.textContent = text;
    article.hidden = false;
}

showTranscript().catch(() => {
    document.getElementById("status").textContent = "This link is incomplete or expired. Ask the sender for a new one.";
});

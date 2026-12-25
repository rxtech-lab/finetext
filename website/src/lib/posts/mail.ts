import { randomUUID } from "node:crypto";
import { credentials } from "./accounts";
import { PostError } from "./billing";
import type { Operation } from "./contracts";
type Mail = Extract<Operation, { action: "email" }>;

function gmail(from: string, m: Mail) {
  if (!/^[^\s<>@]+@[^\s<>@]+$/.test(from)) throw new PostError(422, "Invalid sender.");
  const subject = m.subject
    .match(/.{1,12}/gu)
    ?.map((part) => "=?UTF-8?B?" + Buffer.from(part).toString("base64") + "?=")
    .join("\r\n ");
  const mime = [
    "From: " + from,
    "To: " + m.to.join(", "),
    ...(m.cc.length ? ["Cc: " + m.cc.join(", ")] : []),
    ...(m.bcc.length ? ["Bcc: " + m.bcc.join(", ")] : []),
    "Subject: " + subject,
    "MIME-Version: 1.0",
    "Content-Type: text/plain; charset=UTF-8",
    "Content-Transfer-Encoding: base64",
    "",
    Buffer.from(m.body)
      .toString("base64")
      .match(/.{1,76}/g)
      ?.join("\r\n"),
  ].join("\r\n");
  return { raw: Buffer.from(mime).toString("base64url") };
}
function outlook(m: Mail) {
  const recipients = (list: string[]) => list.map((address) => ({ emailAddress: { address } }));
  return {
    message: {
      subject: m.subject,
      body: { contentType: "Text", content: m.body },
      toRecipients: recipients(m.to),
      ccRecipients: recipients(m.cc),
      bccRecipients: recipients(m.bcc),
    },
    saveToSentItems: true,
  };
}
export async function sendEmail(owner: string, p: Mail) {
  const { token, handle } = await credentials(owner, p, "publish");
  const google = p.platform === "gmail";
  const res = await fetch(
    google
      ? "https://gmail.googleapis.com/gmail/v1/users/me/messages/send"
      : "https://graph.microsoft.com/v1.0/me/sendMail",
    {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(30000),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify(google ? gmail(handle, p) : outlook(p)),
    },
  );
  if (res.status === 401 || res.status === 403) throw new PostError(403, "Reconnect your email account.");
  if (res.status >= 500 || res.status === 408) throw new Error("Unconfirmed delivery");
  if (!res.ok) throw new PostError(422, "The provider declined this email.");
  return {
    remoteMessageID: (google ? (await res.json()).id : res.headers.get("request-id")) || randomUUID(),
    fromAddress: handle,
  };
}

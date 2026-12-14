import { randomBytes } from "crypto";

export interface FirebaseWebConfig { apiKey: string; authDomain: string; projectId: string; appId: string }
const escapeHtml = (text: string) => text.replace(/[&<>"']/g, char => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[char]!));
const scriptJson = (data: unknown) => JSON.stringify(data).replace(/</g, "\\u003c");

/** Only the connection/consent flow lives on the web; no mobile app UI changes. */
export function connectPage(config: FirebaseWebConfig, requestId: string, clientName: string, redirectUri: string, canWrite: boolean) {
  const nonce = randomBytes(18).toString("base64");
  const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Connect to Ledger</title><style nonce="${nonce}">
:root{color-scheme:light;color:#232820;background:#f6f5f0;font:17px/1.6 Georgia,serif}
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px}
main{width:min(100%,460px)}header{font:700 13px/1.4 sans-serif;letter-spacing:.18em;text-transform:uppercase;color:#4c4f47}
h1{font-size:42px;line-height:1.1;font-weight:400;margin:25px 0}p{overflow-wrap:anywhere}
section{border-block:1px solid #d6d8cd;padding:12px 0;margin:24px 0}label{display:block;margin:12px 0}
input:not([type=checkbox]),button{width:100%;padding:13px 16px;border:1px solid #b8bdae;border-radius:8px;font:15px/1.4 sans-serif}
input{background:#fff;color:#232820}button{cursor:pointer;background:#1f5d3f;color:#fff;margin:8px 0}
button.secondary{background:transparent;color:#232820}button:disabled{opacity:.5;cursor:default}
:focus-visible{outline:3px solid #a16c32;outline-offset:3px}small{color:#4c4f47;font:13px/1.5 sans-serif}
[hidden]{display:none!important}#status{min-height:24px;font:14px/1.5 sans-serif}
</style></head><body><main><header>Ledger · Connections</header>
<h1>Connect your agent.</h1>
<p><strong>${escapeHtml(clientName)}</strong> is requesting access to your Ledger account.</p>
<small>Return address: ${escapeHtml(new URL(redirectUri).origin)}</small>
<section><p>Read accounts, balances, tags, transactions, friends, and Insights.</p>
${canWrite ? '<label><input type="checkbox" id="write"> Also allow creating, editing, and deleting transactions, including shared expenses with existing friends</label>' : ""}
<small>Use the same sign-in as the Ledger app. Your password stays with Firebase Authentication.</small></section>
<div id="signin"><button id="google" type="button">Continue with Google</button>
<form id="email-form"><label>Email<input id="email" type="email" autocomplete="username" required></label>
<label>Password<input id="password" type="password" autocomplete="current-password" required></label>
<button class="secondary" type="submit">Sign in with email</button></form></div>
<div id="consent" hidden><p id="identity"></p><button id="approve" type="button">Allow connection</button></div>
<p id="status" role="status" aria-live="polite"></p>
<script type="module" nonce="${nonce}">
import {initializeApp} from 'https://www.gstatic.com/firebasejs/12.6.0/firebase-app.js';
import {getAuth,inMemoryPersistence,setPersistence,signInWithPopup,GoogleAuthProvider,signInWithEmailAndPassword,signOut} from 'https://www.gstatic.com/firebasejs/12.6.0/firebase-auth.js';
const auth=getAuth(initializeApp(${scriptJson(config)}));
await setPersistence(auth,inMemoryPersistence);
const status=document.getElementById('status');
function signedIn(result){document.getElementById('signin').hidden=true;document.getElementById('consent').hidden=false;document.getElementById('identity').textContent='Signed in as '+result.user.email;status.textContent='';}
function failed(){status.textContent='Sign-in could not finish. Check your details and try again.';}
document.getElementById('google').onclick=async()=>{try{signedIn(await signInWithPopup(auth,new GoogleAuthProvider()));}catch{failed();}};
document.getElementById('email-form').onsubmit=async(event)=>{event.preventDefault();try{signedIn(await signInWithEmailAndPassword(auth,document.getElementById('email').value,document.getElementById('password').value));document.getElementById('password').value='';}catch{failed();}};
document.getElementById('approve').onclick=async(event)=>{
event.target.disabled=true;
try{
const response=await fetch('/approve',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({requestId:${scriptJson(requestId)},idToken:await auth.currentUser.getIdToken(),allowWrite:document.getElementById('write')?.checked??false})});
const result=await response.json();
if(!response.ok)throw new Error();
await signOut(auth);window.location.assign(result.redirect);
}catch{status.textContent='Connection could not finish. Start the connection again from your agent.';event.target.disabled=false;}
};
</script></main></body></html>`;
  return {
    html,
    csp: `default-src 'none'; script-src 'nonce-${nonce}' https://www.gstatic.com https://apis.google.com; style-src 'nonce-${nonce}'; connect-src 'self' https://identitytoolkit.googleapis.com https://securetoken.googleapis.com https://www.googleapis.com https://${config.authDomain}; frame-src https://${config.authDomain} https://apis.google.com https://accounts.google.com; img-src 'self' https://www.gstatic.com; base-uri 'none'; form-action 'self'; frame-ancestors 'none'`,
  };
}

import { onRequest } from "firebase-functions/v2/https";
import { defineString } from "firebase-functions/params";
import * as admin from "firebase-admin";
import { createMcpApp } from "./app";
import { Express } from "express";

const PUBLIC_URL = defineString("MCP_PUBLIC_URL", { description: "Dedicated Firebase Hosting HTTPS origin for Ledger MCP (no path)." });
const FIREBASE_WEB_CONFIG = defineString("MCP_FIREBASE_WEB_CONFIG", { description: "Public Firebase web app config JSON: apiKey, authDomain, projectId and appId." });
let app: Express | undefined;

/** Mounted at a dedicated Firebase Hosting origin; no API keys or service-account files reach agents. */
export const ledgerMcp = onRequest({ region: "asia-south1", timeoutSeconds: 60, maxInstances: 10, invoker: "public" }, (req, res) => {
  try {
    if (!app) {
      const config = JSON.parse(FIREBASE_WEB_CONFIG.value());
      if (config.projectId !== admin.app().options.projectId && config.projectId !== process.env.GCLOUD_PROJECT) {
        throw new Error("MCP web config must use the same Firebase project as Ledger.");
      }
      app = createMcpApp(admin.firestore(), admin.auth(), PUBLIC_URL.value(), config);
    }
    app(req, res);
  } catch {
    res.status(503).json({ error: "mcp_not_configured" });
  }
});

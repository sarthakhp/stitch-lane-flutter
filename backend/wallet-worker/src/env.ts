export interface Env {
  FIREBASE_PROJECT_ID: string;
  GEMINI_API_KEY: string;
  SARVAM_API_KEY: string;
  /** Full Firebase/GCP service account key JSON, as a single-line string secret. */
  FIREBASE_SERVICE_ACCOUNT_JSON: string;
}

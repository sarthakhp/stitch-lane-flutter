export interface Env {
  FIREBASE_PROJECT_NUMBER: string;
  /** 'off' | 'monitor' (log failures, allow) | 'enforce' (reject). */
  APP_CHECK_MODE: string;
  /** Per-uid request limiter (Workers rate limiting binding, free). */
  USER_LIMITER: { limit(opts: { key: string }): Promise<{ success: boolean }> };
  FIREBASE_PROJECT_ID: string;
  GEMINI_API_KEY: string;
  SARVAM_API_KEY: string;
  /** Full Firebase/GCP service account key JSON, as a single-line string secret. */
  FIREBASE_SERVICE_ACCOUNT_JSON: string;
}

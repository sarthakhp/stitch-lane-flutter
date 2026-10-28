CREATE TABLE customers (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        phone_number TEXT,
        description TEXT,
        created TEXT NOT NULL
      );

CREATE TABLE orders (
        id TEXT PRIMARY KEY,
        customer_id TEXT NOT NULL,
        title TEXT,
        due_date TEXT NOT NULL,
        description TEXT,
        created TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        value INTEGER,
        is_paid INTEGER NOT NULL DEFAULT 0,
        image_paths TEXT NOT NULL DEFAULT '[]',
        payment_date TEXT,
        payments TEXT NOT NULL DEFAULT '[]',
        total_paid_amount INTEGER NOT NULL DEFAULT 0,
        audio_file_path TEXT,
        audio_file_paths TEXT,
        FOREIGN KEY (customer_id) REFERENCES customers(id)
      );

CREATE INDEX idx_orders_customer_id ON orders(customer_id);

CREATE INDEX idx_orders_status ON orders(status);

CREATE INDEX idx_orders_due_date ON orders(due_date);

CREATE TABLE measurements (
        id TEXT PRIMARY KEY,
        customer_id TEXT NOT NULL,
        description TEXT NOT NULL,
        created TEXT NOT NULL,
        modified TEXT NOT NULL,
        audio_file_path TEXT,
        audio_file_paths TEXT,
        structured_data TEXT,
        FOREIGN KEY (customer_id) REFERENCES customers(id)
      );

CREATE INDEX idx_measurements_customer_id ON measurements(customer_id);

CREATE TABLE settings (
        key TEXT PRIMARY KEY,
        due_date_warning_threshold INTEGER NOT NULL DEFAULT 3,
        pending_orders_reminder_enabled INTEGER NOT NULL DEFAULT 0,
        pending_orders_reminder_time TEXT NOT NULL DEFAULT '08:30',
        auto_backup_enabled INTEGER NOT NULL DEFAULT 0,
        auto_backup_time TEXT NOT NULL DEFAULT '03:00',
        last_backup_time TEXT,
        debug_logs_enabled INTEGER NOT NULL DEFAULT 1,
        ai_chat_model TEXT,
        ai_formatting_model TEXT,
        last_backup_status TEXT,
        last_backup_error TEXT,
        stt_model TEXT,
        tts_speaker TEXT,
        common_garment_headings TEXT
      );

CREATE TABLE sync_outbox (
        collection   TEXT NOT NULL,
        entity_id    TEXT NOT NULL,
        op           TEXT NOT NULL,
        enqueued_at  INTEGER NOT NULL,
        PRIMARY KEY (collection, entity_id)
      );

CREATE TABLE sync_meta (
        key   TEXT PRIMARY KEY,
        value TEXT
      );

CREATE TABLE sync_quarantine (
        id             TEXT PRIMARY KEY,
        collection     TEXT NOT NULL,
        entity_id      TEXT NOT NULL,
        op             TEXT NOT NULL,
        payload        TEXT,
        reason         TEXT NOT NULL,
        quarantined_at INTEGER NOT NULL
      );

CREATE TABLE measurement_fields (
        id TEXT PRIMARY KEY,
        label TEXT NOT NULL,
        aliases TEXT NOT NULL DEFAULT '[]',
        sort_order INTEGER NOT NULL
      );

CREATE INDEX idx_measurement_fields_sort_order ON measurement_fields(sort_order);

CREATE TABLE ai_usage_events (
        id TEXT PRIMARY KEY,
        occurred_at INTEGER NOT NULL,
        caller_tag TEXT NOT NULL,
        run_id TEXT,
        provider TEXT NOT NULL,
        model TEXT NOT NULL,
        kind TEXT NOT NULL,
        input_tokens INTEGER,
        output_tokens INTEGER,
        total_tokens INTEGER,
        audio_input_ms INTEGER,
        audio_output_ms INTEGER,
        input_chars INTEGER,
        duration_ms INTEGER NOT NULL,
        estimated_cost_usd REAL,
        error_code TEXT,
        meta TEXT
      );

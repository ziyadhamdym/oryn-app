CREATE TABLE share_ai_contexts (
  share_id TEXT PRIMARY KEY REFERENCES share_links(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL,
  recording_version INTEGER NOT NULL,
  transcript_json TEXT NOT NULL,
  frames_json TEXT NOT NULL
);

CREATE TRIGGER clear_ai_context_on_share_change
AFTER UPDATE OF status, visibility ON share_links
WHEN NEW.status <> 'active' OR NEW.visibility <> 'anyone_with_link'
BEGIN
  DELETE FROM share_ai_contexts WHERE share_id = NEW.id;
END;

CREATE TRIGGER clear_ai_context_on_recording_change
AFTER UPDATE OF version, availability_status ON recordings
WHEN NEW.version <> OLD.version OR NEW.availability_status = 'deleted'
BEGIN
  DELETE FROM share_ai_contexts WHERE share_id IN (
    SELECT id FROM share_links WHERE recording_id = NEW.id
  );
END;

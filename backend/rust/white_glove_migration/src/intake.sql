CREATE TABLE wgb_schema(version INTEGER PRIMARY KEY CHECK(version=1));
INSERT INTO wgb_schema VALUES(1);
CREATE TABLE wgb_upload(
 tenant TEXT NOT NULL, clinic INTEGER NOT NULL, workspace TEXT NOT NULL, id TEXT NOT NULL,
 owner INTEGER NOT NULL, format TEXT NOT NULL, byte_count INTEGER NOT NULL CHECK(byte_count>0 AND byte_count<=1048576),
 part_count INTEGER NOT NULL CHECK(part_count>0 AND part_count<=128),
 digest TEXT NOT NULL CHECK(length(digest)=64), retention_until INTEGER NOT NULL,
 key_tag TEXT NOT NULL CHECK(length(key_tag)=64),
 state TEXT NOT NULL CHECK(state IN('pending','quarantine','profiled','blocked','withdrawn')),
 PRIMARY KEY(tenant,clinic,workspace,id),
 FOREIGN KEY(tenant,clinic,workspace) REFERENCES workspace(tenant,clinic,id)
);
CREATE TABLE wgb_part(
 tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,upload TEXT NOT NULL,part INTEGER NOT NULL CHECK(part>=0),
 byte_count INTEGER NOT NULL CHECK(byte_count>0 AND byte_count<=32768),digest TEXT NOT NULL CHECK(length(digest)=64),
 nonce BLOB NOT NULL CHECK(length(nonce)=12),ciphertext BLOB NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,upload,part),
 FOREIGN KEY(tenant,clinic,workspace,upload) REFERENCES wgb_upload(tenant,clinic,workspace,id)
);
CREATE TABLE wgb_review(
 tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,upload TEXT NOT NULL,
 digest TEXT NOT NULL,scanner TEXT NOT NULL CHECK(scanner='synthetic-structure-v1'),
 result TEXT NOT NULL CHECK(result IN('profiled','blocked')),nonce BLOB,ciphertext BLOB,profile_digest TEXT,reason TEXT,
 PRIMARY KEY(tenant,clinic,workspace,upload),
 FOREIGN KEY(tenant,clinic,workspace,upload) REFERENCES wgb_upload(tenant,clinic,workspace,id),
 CHECK((result='profiled' AND length(nonce)=12 AND ciphertext IS NOT NULL AND length(profile_digest)=64 AND reason IS NULL) OR (result='blocked' AND nonce IS NULL AND ciphertext IS NULL AND profile_digest IS NULL AND reason IN('structure_or_encoding','resource_limit')))
);
CREATE TRIGGER wgb_part_no_update BEFORE UPDATE ON wgb_part BEGIN SELECT RAISE(ABORT,'immutable encrypted part'); END;
CREATE TRIGGER wgb_part_no_delete BEFORE DELETE ON wgb_part BEGIN SELECT RAISE(ABORT,'immutable encrypted part'); END;
CREATE TRIGGER wgb_review_no_update BEFORE UPDATE ON wgb_review BEGIN SELECT RAISE(ABORT,'immutable review'); END;
CREATE TRIGGER wgb_review_no_delete BEFORE DELETE ON wgb_review BEGIN SELECT RAISE(ABORT,'immutable review'); END;
CREATE TRIGGER wgb_upload_no_delete BEFORE DELETE ON wgb_upload BEGIN SELECT RAISE(ABORT,'retention review required'); END;
CREATE TRIGGER wgb_upload_metadata_immutable BEFORE UPDATE ON wgb_upload
WHEN NEW.tenant<>OLD.tenant OR NEW.clinic<>OLD.clinic OR NEW.workspace<>OLD.workspace OR NEW.id<>OLD.id OR NEW.owner<>OLD.owner OR NEW.format<>OLD.format OR NEW.byte_count<>OLD.byte_count OR NEW.part_count<>OLD.part_count OR NEW.digest<>OLD.digest OR NEW.retention_until<>OLD.retention_until OR NEW.key_tag<>OLD.key_tag
BEGIN SELECT RAISE(ABORT,'immutable upload metadata'); END;
CREATE TRIGGER wgb_upload_state_transition BEFORE UPDATE OF state ON wgb_upload
WHEN NOT ((OLD.state='pending' AND NEW.state IN('quarantine','withdrawn')) OR (OLD.state='quarantine' AND NEW.state IN('profiled','blocked','withdrawn')) OR (OLD.state IN('profiled','blocked') AND NEW.state='withdrawn'))
BEGIN SELECT RAISE(ABORT,'invalid intake transition'); END;
CREATE TABLE wgb_event(
 tenant TEXT NOT NULL, clinic INTEGER NOT NULL, workspace TEXT NOT NULL, upload TEXT NOT NULL,
 seq INTEGER NOT NULL, actor INTEGER NOT NULL, generation INTEGER NOT NULL, event TEXT NOT NULL, occurred_at INTEGER NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,upload,seq),
 FOREIGN KEY(tenant,clinic,workspace,upload) REFERENCES wgb_upload(tenant,clinic,workspace,id)
);
CREATE TRIGGER wgb_event_no_update BEFORE UPDATE ON wgb_event BEGIN SELECT RAISE(ABORT,'immutable intake event'); END;
CREATE TRIGGER wgb_event_no_delete BEFORE DELETE ON wgb_event BEGIN SELECT RAISE(ABORT,'immutable intake event'); END;

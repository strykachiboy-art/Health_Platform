CREATE TABLE wgc2_schema(version INTEGER PRIMARY KEY CHECK(version=1));
INSERT INTO wgc2_schema VALUES(1);
CREATE TABLE wgc2_mapping(
 tenant TEXT NOT NULL, clinic INTEGER NOT NULL, workspace TEXT NOT NULL, version INTEGER NOT NULL,
 dataset TEXT NOT NULL, upload TEXT NOT NULL, source_sha TEXT NOT NULL CHECK(length(source_sha)=64), profile_sha TEXT NOT NULL CHECK(length(profile_sha)=64),
 maker INTEGER NOT NULL, maker_generation INTEGER NOT NULL, reviewer INTEGER NOT NULL, reviewer_generation INTEGER NOT NULL,
 as_of TEXT NOT NULL, entity TEXT NOT NULL, nonce BLOB NOT NULL CHECK(length(nonce)=12), ciphertext BLOB NOT NULL,
 created_at INTEGER NOT NULL, PRIMARY KEY(tenant,clinic,workspace,version),
 FOREIGN KEY(tenant,clinic,workspace,version) REFERENCES mapping_version(tenant,clinic,workspace,version),
 FOREIGN KEY(tenant,clinic,workspace,upload) REFERENCES wgb_upload(tenant,clinic,workspace,id),
 CHECK(maker<>reviewer), CHECK(version>0), CHECK(entity IN('consultation','prescription','allergy','lab_result','invoice','inventory','document'))
);
CREATE TABLE wgc2_preview(
 tenant TEXT NOT NULL, clinic INTEGER NOT NULL, workspace TEXT NOT NULL, version INTEGER NOT NULL,
 builder INTEGER NOT NULL, builder_generation INTEGER NOT NULL, job TEXT NOT NULL, epoch INTEGER NOT NULL,
 digest TEXT NOT NULL CHECK(length(digest)=64), nonce BLOB NOT NULL CHECK(length(nonce)=12), ciphertext BLOB NOT NULL,
 records INTEGER NOT NULL CHECK(records BETWEEN 1 AND 4096), blocked INTEGER NOT NULL CHECK(blocked BETWEEN 0 AND records),
 excluded INTEGER NOT NULL CHECK(excluded BETWEEN 0 AND records), warnings INTEGER NOT NULL CHECK(warnings>=0), created_at INTEGER NOT NULL,
 CHECK(blocked+excluded<=records),
 PRIMARY KEY(tenant,clinic,workspace,version),
 FOREIGN KEY(tenant,clinic,workspace,version) REFERENCES wgc2_mapping(tenant,clinic,workspace,version),
 FOREIGN KEY(tenant,clinic,workspace,job) REFERENCES job(tenant,clinic,workspace,id)
);
CREATE TABLE wgc2_decision(
 tenant TEXT NOT NULL, clinic INTEGER NOT NULL, workspace TEXT NOT NULL, version INTEGER NOT NULL,
 approval_id TEXT NOT NULL, mapping_sha TEXT NOT NULL CHECK(length(mapping_sha)=64), preview_sha TEXT NOT NULL CHECK(length(preview_sha)=64),
 warning_count INTEGER NOT NULL CHECK(warning_count>=0), reason TEXT NOT NULL, decided_at INTEGER NOT NULL,
 digest TEXT NOT NULL CHECK(length(digest)=64), nonce BLOB NOT NULL CHECK(length(nonce)=12), ciphertext BLOB NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,version),
 FOREIGN KEY(tenant,clinic,workspace,version) REFERENCES wgc2_preview(tenant,clinic,workspace,version),
 FOREIGN KEY(tenant,clinic,workspace,approval_id) REFERENCES approval(tenant,clinic,workspace,id)
);
CREATE TABLE wgc2_event(
 tenant TEXT NOT NULL, clinic INTEGER NOT NULL, workspace TEXT NOT NULL, seq INTEGER NOT NULL,
 version INTEGER NOT NULL, actor INTEGER NOT NULL, generation INTEGER NOT NULL, kind TEXT NOT NULL,
 occurred_at INTEGER NOT NULL, PRIMARY KEY(tenant,clinic,workspace,seq),
 FOREIGN KEY(tenant,clinic,workspace,version) REFERENCES wgc2_mapping(tenant,clinic,workspace,version)
);
CREATE TRIGGER wgc2_mapping_no_update BEFORE UPDATE ON wgc2_mapping BEGIN SELECT RAISE(ABORT,'immutable mapping'); END;
CREATE TRIGGER wgc2_mapping_no_delete BEFORE DELETE ON wgc2_mapping BEGIN SELECT RAISE(ABORT,'immutable mapping'); END;
CREATE TRIGGER wgc2_preview_no_update BEFORE UPDATE ON wgc2_preview BEGIN SELECT RAISE(ABORT,'immutable preview'); END;
CREATE TRIGGER wgc2_preview_no_delete BEFORE DELETE ON wgc2_preview BEGIN SELECT RAISE(ABORT,'immutable preview'); END;
CREATE TRIGGER wgc2_decision_no_update BEFORE UPDATE ON wgc2_decision BEGIN SELECT RAISE(ABORT,'immutable decision'); END;
CREATE TRIGGER wgc2_decision_no_delete BEFORE DELETE ON wgc2_decision BEGIN SELECT RAISE(ABORT,'immutable decision'); END;
CREATE TRIGGER wgc2_event_no_update BEFORE UPDATE ON wgc2_event BEGIN SELECT RAISE(ABORT,'immutable mapping event'); END;
CREATE TRIGGER wgc2_event_no_delete BEFORE DELETE ON wgc2_event BEGIN SELECT RAISE(ABORT,'immutable mapping event'); END;

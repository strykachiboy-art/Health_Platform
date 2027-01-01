CREATE TABLE wgd_schema(version INTEGER PRIMARY KEY CHECK(version=1));
INSERT INTO wgd_schema VALUES(1);
CREATE TABLE wgd_manifest(
 tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,id TEXT NOT NULL,
 owner INTEGER NOT NULL,owner_generation INTEGER NOT NULL,reviewer INTEGER NOT NULL,reviewer_generation INTEGER NOT NULL,
 digest TEXT NOT NULL CHECK(length(digest)=64),records INTEGER NOT NULL CHECK(records BETWEEN 1 AND 4096),
 nonce BLOB NOT NULL CHECK(length(nonce)=12),ciphertext BLOB NOT NULL,created_at INTEGER NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,id),CHECK(owner<>reviewer),
 FOREIGN KEY(tenant,clinic,workspace) REFERENCES workspace(tenant,clinic,id)
);
CREATE TABLE wgd_run(
 tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,manifest TEXT NOT NULL,attempt INTEGER NOT NULL CHECK(attempt IN(1,2)),
 worker INTEGER NOT NULL,generation INTEGER NOT NULL,job TEXT NOT NULL,epoch INTEGER NOT NULL,
 digest TEXT NOT NULL CHECK(length(digest)=64),accepted INTEGER NOT NULL CHECK(accepted>=0),rejected INTEGER NOT NULL CHECK(rejected>=0),excluded INTEGER NOT NULL CHECK(excluded>=0),
 nonce BLOB NOT NULL CHECK(length(nonce)=12),ciphertext BLOB NOT NULL,created_at INTEGER NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,manifest,attempt),
 FOREIGN KEY(tenant,clinic,workspace,manifest) REFERENCES wgd_manifest(tenant,clinic,workspace,id),
 FOREIGN KEY(tenant,clinic,workspace,job) REFERENCES job(tenant,clinic,workspace,id)
);
CREATE TABLE wgd_review(
 tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,manifest TEXT NOT NULL,
 actor INTEGER NOT NULL,generation INTEGER NOT NULL,report_sha TEXT NOT NULL CHECK(length(report_sha)=64),
 decision TEXT NOT NULL CHECK(decision IN('accept_for_domain_validation','reject')),reason TEXT NOT NULL,
 digest TEXT NOT NULL CHECK(length(digest)=64),nonce BLOB NOT NULL CHECK(length(nonce)=12),ciphertext BLOB NOT NULL,decided_at INTEGER NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,manifest),
 FOREIGN KEY(tenant,clinic,workspace,manifest) REFERENCES wgd_manifest(tenant,clinic,workspace,id)
);
CREATE TABLE wgd_event(
 tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,seq INTEGER NOT NULL,
 manifest TEXT NOT NULL,actor INTEGER NOT NULL,generation INTEGER NOT NULL,kind TEXT NOT NULL,occurred_at INTEGER NOT NULL,
 PRIMARY KEY(tenant,clinic,workspace,seq),
 FOREIGN KEY(tenant,clinic,workspace,manifest) REFERENCES wgd_manifest(tenant,clinic,workspace,id)
);
CREATE TRIGGER wgd_manifest_no_update BEFORE UPDATE ON wgd_manifest BEGIN SELECT RAISE(ABORT,'immutable manifest'); END;
CREATE TRIGGER wgd_manifest_no_delete BEFORE DELETE ON wgd_manifest BEGIN SELECT RAISE(ABORT,'immutable manifest'); END;
CREATE TRIGGER wgd_run_no_update BEFORE UPDATE ON wgd_run BEGIN SELECT RAISE(ABORT,'immutable dry run'); END;
CREATE TRIGGER wgd_run_no_delete BEFORE DELETE ON wgd_run BEGIN SELECT RAISE(ABORT,'immutable dry run'); END;
CREATE TRIGGER wgd_review_no_update BEFORE UPDATE ON wgd_review BEGIN SELECT RAISE(ABORT,'immutable review'); END;
CREATE TRIGGER wgd_review_no_delete BEFORE DELETE ON wgd_review BEGIN SELECT RAISE(ABORT,'immutable review'); END;
CREATE TRIGGER wgd_event_no_update BEFORE UPDATE ON wgd_event BEGIN SELECT RAISE(ABORT,'immutable event'); END;
CREATE TRIGGER wgd_event_no_delete BEFORE DELETE ON wgd_event BEGIN SELECT RAISE(ABORT,'immutable event'); END;

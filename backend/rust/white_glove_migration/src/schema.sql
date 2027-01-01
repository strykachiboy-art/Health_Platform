PRAGMA foreign_keys=ON;
CREATE TABLE authority (
    actor INTEGER NOT NULL, tenant TEXT NOT NULL, clinic INTEGER NOT NULL,
    generation INTEGER NOT NULL CHECK(generation>0), active INTEGER NOT NULL CHECK(active IN(0,1)),
    kind TEXT NOT NULL CHECK(kind IN('customer','worker')),
    PRIMARY KEY(actor,tenant,clinic)
);
CREATE TABLE workspace (
    tenant TEXT NOT NULL,clinic INTEGER NOT NULL,id TEXT NOT NULL,
    created_by INTEGER NOT NULL, created_at INTEGER NOT NULL,
    contract TEXT NOT NULL CHECK(contract='wg-a.v1'),
    state TEXT NOT NULL CHECK(state='empty_synthetic'),
    PRIMARY KEY(tenant,clinic,id)
);
CREATE TABLE job (
    tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,id TEXT NOT NULL,
    epoch INTEGER NOT NULL DEFAULT 0 CHECK(epoch>=0),
    holder INTEGER, holder_generation INTEGER, lease_until INTEGER,
    checkpoint INTEGER NOT NULL DEFAULT 0 CHECK(checkpoint>=0),
    digest TEXT,
    PRIMARY KEY(tenant,clinic,workspace,id),
    FOREIGN KEY(tenant,clinic,workspace) REFERENCES workspace(tenant,clinic,id),
    CHECK((holder IS NULL AND holder_generation IS NULL AND lease_until IS NULL) OR
          (holder IS NOT NULL AND holder_generation IS NOT NULL AND lease_until IS NOT NULL)),
    CHECK((checkpoint=0 AND digest IS NULL) OR (checkpoint>0 AND length(digest)=64))
);
CREATE TABLE operation (
    tenant TEXT NOT NULL, clinic INTEGER NOT NULL,actor INTEGER NOT NULL,operation_id TEXT NOT NULL,
    request_sha TEXT NOT NULL, result TEXT NOT NULL,
    PRIMARY KEY(tenant,clinic,actor,operation_id)
);
CREATE TABLE event (
    seq INTEGER NOT NULL,
    tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,
    actor INTEGER NOT NULL, generation INTEGER NOT NULL,
    kind TEXT NOT NULL, job_id TEXT, epoch INTEGER, checkpoint INTEGER,
    occurred_at INTEGER NOT NULL,
    PRIMARY KEY(tenant,clinic,workspace,seq),
    FOREIGN KEY(tenant,clinic,workspace) REFERENCES workspace(tenant,clinic,id)
);
-- Reserved versioned mapping and approval states. WG-C supplies reviewed
-- mutation contracts; WG-A exposes NO mapping/approval writes.
CREATE TABLE mapping_version (
    tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,version INTEGER NOT NULL,
    digest TEXT NOT NULL CHECK(length(digest)=64),
    PRIMARY KEY(tenant,clinic,workspace,version),
    FOREIGN KEY(tenant,clinic,workspace) REFERENCES workspace(tenant,clinic,id)
);
CREATE TABLE approval (
    tenant TEXT NOT NULL,clinic INTEGER NOT NULL,workspace TEXT NOT NULL,mapping_version INTEGER NOT NULL,
    id TEXT NOT NULL,actor INTEGER NOT NULL,generation INTEGER NOT NULL,
    decision TEXT NOT NULL CHECK(decision IN('approve','reject')),
    PRIMARY KEY(tenant,clinic,workspace,id),
    FOREIGN KEY(tenant,clinic,workspace,mapping_version) REFERENCES mapping_version(tenant,clinic,workspace,version)
);
CREATE TRIGGER no_event_update BEFORE UPDATE ON event BEGIN SELECT RAISE(ABORT,'immutable event'); END;
CREATE TRIGGER no_event_delete BEFORE DELETE ON event BEGIN SELECT RAISE(ABORT,'immutable event'); END;
CREATE TRIGGER no_operation_update BEFORE UPDATE ON operation BEGIN SELECT RAISE(ABORT,'immutable operation'); END;
CREATE TRIGGER no_operation_delete BEFORE DELETE ON operation BEGIN SELECT RAISE(ABORT,'immutable operation'); END;
CREATE TRIGGER no_mapping_update BEFORE UPDATE ON mapping_version BEGIN SELECT RAISE(ABORT,'immutable mapping'); END;
CREATE TRIGGER no_mapping_delete BEFORE DELETE ON mapping_version BEGIN SELECT RAISE(ABORT,'immutable mapping'); END;
CREATE TRIGGER no_approval_update BEFORE UPDATE ON approval BEGIN SELECT RAISE(ABORT,'immutable approval'); END;
CREATE TRIGGER no_approval_delete BEFORE DELETE ON approval BEGIN SELECT RAISE(ABORT,'immutable approval'); END;

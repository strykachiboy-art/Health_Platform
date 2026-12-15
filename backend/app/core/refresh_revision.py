"""Response comparison only. Never an authorization, conditional read, or mutation token."""
import hashlib
import json


def revision_for(payload, *, scope, volatile=()):
    """Compare authorized wire payloads after every normal server revalidation.

    Canonical JSON retains array order and all meaningful fields, including
    waiting-room states, pagination and permission-dependent response shape.
    Only explicitly named presentation clocks are excluded. No cache or I/O.
    """
    def clean(value):
        if isinstance(value, dict):
            return {k: clean(v) for k, v in value.items() if k not in volatile}
        if isinstance(value, (list, tuple)):
            return [clean(v) for v in value]
        return value
    wire = json.dumps([scope, clean(payload)], sort_keys=True, separators=(',', ':'), ensure_ascii=True, allow_nan=False)
    return hashlib.sha256(wire.encode('ascii')).hexdigest()

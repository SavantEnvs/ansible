#!/usr/bin/env python3
"""Shared helpers for the ansible Atheris harnesses (mayhem/harnesses).

Each harness imports ansible under atheris.instrument_imports(include=["ansible"]) so SanCov-style
coverage comes from ansible's own code; third-party libraries (jinja2, yaml, cryptography) stay
uninstrumented, like apt libraries in a C image.
"""
import os
import tempfile

_TMPDIR = None


def scratch_dir():
    """A per-process scratch directory under $TMPDIR (Mayhem mounts the image read-only)."""
    global _TMPDIR
    if _TMPDIR is None:
        _TMPDIR = tempfile.mkdtemp(prefix="ansible-fuzz-", dir=os.environ.get("TMPDIR") or None)
    return _TMPDIR


def write_input(name, data):
    """(Re)write the input to a fixed scratch path; every input overwrites the previous one."""
    path = os.path.join(scratch_dir(), name)
    with open(path, "wb") as f:
        f.write(data)
    return path


# Lookups that only transform their in-memory arguments. Every other lookup (pipe, file, env, url,
# password, template, ...) runs commands, reads host files or the environment, hits the network or
# writes files, so an input's result would depend on more than the input.
ALLOWED_LOOKUPS = frozenset(
    {"items", "list", "dict", "sequence", "together", "nested", "indexed_items", "subelements"}
)


def restrict_lookups():
    """Allow-list lookup plugins for templating done on untrusted input.

    The templating engine resolves every lookup through lookup_loader.get
    (_internal/_templating/_jinja_plugins.py), so replacing it covers lookup(), query() and
    with_<lookup>. A lookup outside ALLOWED_LOOKUPS resolves to None and fails as "lookup plugin not
    found" (an AnsibleError), like an unknown plugin.
    """
    from ansible.plugins.loader import lookup_loader

    if getattr(lookup_loader.get, "_fuzz_restricted", False):
        return
    orig_get = lookup_loader.get

    def _safe_get(name, *args, **kwargs):
        short = str(name).rsplit(".", 1)[-1]
        if short not in ALLOWED_LOOKUPS:
            return None
        return orig_get(short, *args, **kwargs)

    _safe_get._fuzz_restricted = True
    lookup_loader.get = _safe_get

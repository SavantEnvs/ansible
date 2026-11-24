#!/usr/bin/env python3
"""ansible.playbook.Playbook.load: playbook object loading (plays, blocks, tasks, handlers, roles
lists, field attribute validation, module-args parsing). Untrusted input: playbook files.

Hermeticity: Playbook.load reads the file as trusted templates and templates import_playbook,
import_tasks/import_handlers and import_role names at load time, so lookup plugins are allow-listed
with _common.restrict_lookups() (pipe/file/env/url/password would run commands, read host state, hit
the network or write files); others fail as "lookup plugin not found", an AnsibleError.
The collection loader is installed once at startup, as CLI.run does.
"""
import sys
import atheris

with atheris.instrument_imports(include=["ansible"]):
    from ansible.errors import AnsibleError
    from ansible.parsing.dataloader import DataLoader
    from ansible.playbook import Playbook
    from ansible.plugins.loader import init_plugin_loader
    from ansible.vars.manager import VariableManager
    import _common

# What CLI.run does before loading a playbook: install the collection finder. Without it every
# plugin resolution (lookups, collection roles) raises NotImplementedError, a harness artifact. It is
# set up once and only reads the configured (absent) collection paths.
init_plugin_loader()
_common.restrict_lookups()


def TestOneInput(data):
    path = _common.write_input("play.yml", data)
    loader = DataLoader()
    try:
        pb = Playbook.load(path, variable_manager=VariableManager(loader=loader), loader=loader)
        for play in pb.get_plays():
            play.compile()
            play.get_vars()
            play.get_roles()
    except AnsibleError:
        pass


def main():
    atheris.Setup(sys.argv, TestOneInput)
    atheris.Fuzz()


if __name__ == "__main__":
    main()

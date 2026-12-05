# Applies authentik's built-in blueprints and then ours to a throwaway database, as the worker does
# at startup, and fails if one of ours doesn't import. Runs in the server image as
# `ak shell < scripts/authentik-blueprints.py`, with ours mounted at /blueprints/custom.
import sys

from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.importer import Importer
from authentik.blueprints.v1.meta.registry import BaseMetaModel, registry
from authentik.blueprints.v1.tasks import blueprints_find, check_blueprint_v1_file

# Discovery creates the BlueprintInstance rows that metaapplyblueprint looks up by name.
for blueprint in blueprints_find():
    check_blueprint_v1_file(blueprint)

failed = False
for directory in ("system/", "default/", "custom/"):
    for instance in BlueprintInstance.objects.filter(path__startswith=directory).order_by("path"):
        importer = Importer.from_string(instance.retrieve(), instance.context)
        valid, logs = importer.validate()
        ok = valid and importer.apply()
        # Serializers drop attrs they don't know, so a misspelled field imports and does nothing.
        for entry in importer.blueprint.entries if directory == "custom/" else []:
            model = registry.get_model(*entry.get_model(importer.blueprint).split("."))
            serializer = model.serializer()() if issubclass(model, BaseMetaModel) else model().serializer()
            for key in set(entry.attrs or {}) - {k for k, f in serializer.fields.items() if not f.read_only}:
                print(f"  {instance.path}: {entry.get_model(importer.blueprint)}: unknown attr {key!r}")
                ok = False
        for log in logs if not ok else []:
            if log.log_level in ("warning", "error"):
                print(f"  {instance.path}: {log.event}: {log.attributes}")
        print(f"{'ok  ' if ok else 'FAIL'} {instance.path}")
        failed |= not ok
sys.exit(1 if failed else 0)

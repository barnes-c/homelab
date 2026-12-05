# Applies authentik's built-in blueprints and then ours to a throwaway database, the way the
# worker's discovery does, and fails if any of ours doesn't import. Runs inside the server image:
#   ak shell < scripts/authentik-blueprints.py
# with our blueprints mounted at /blueprints/custom (the path the worker uses).
import sys

from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.importer import Importer
from authentik.blueprints.v1.labels import LABEL_AUTHENTIK_INSTANTIATE
from authentik.blueprints.v1.meta.registry import BaseMetaModel, registry
from authentik.blueprints.v1.tasks import blueprints_find


def register(directories):
    """Create the BlueprintInstance rows discovery would, so metaapplyblueprint finds them."""
    instances = []
    for blueprint in blueprints_find():
        if blueprint.path.split("/")[0] not in directories:
            continue
        labels = blueprint.meta.labels if blueprint.meta else {}
        if labels.get(LABEL_AUTHENTIK_INSTANTIATE, "").lower() == "false":
            continue
        instance, _ = BlueprintInstance.objects.get_or_create(
            path=blueprint.path,
            defaults={
                "name": blueprint.meta.name if blueprint.meta else blueprint.path,
                "context": {},
                "enabled": True,
                "managed_models": [],
                "metadata": {},
            },
        )
        instances.append(instance)
    return sorted(instances, key=lambda i: i.path)


def unknown_attrs(instance):
    """Serializers drop attrs they don't know, so a misspelled field imports fine and does nothing."""
    blueprint = Importer.from_string(instance.retrieve(), instance.context).blueprint
    problems = []
    for entry in blueprint.entries:
        if not isinstance(entry.attrs, dict):
            continue
        model = registry.get_model(*entry.get_model(blueprint).split("."))
        if issubclass(model, BaseMetaModel):
            fields = model.serializer()().fields
        else:
            fields = model().serializer().fields
        for key in entry.attrs:
            if key not in fields or fields[key].read_only:
                problems.append(f"{entry.get_model(blueprint)} {entry.id or ''}: unknown attr {key!r}")
    return problems


def apply_all(instances):
    """Apply in passes, since a blueprint may need objects from one applied after it."""
    pending, logs = list(instances), {}
    while pending:
        failed = []
        for instance in pending:
            importer = Importer.from_string(instance.retrieve(), instance.context)
            valid, logs[instance.path] = importer.validate()
            if not (valid and importer.apply()):
                failed.append(instance)
        if len(failed) == len(pending):
            break
        pending = failed
    return pending, logs


builtin = register({"system", "default"})
ours = register({"custom"})

failed, _ = apply_all(builtin)
if failed:
    print(f"built-in blueprints failed: {[i.path for i in failed]}", file=sys.stderr)
    sys.exit(2)

failed, logs = apply_all(ours)
unknown = {instance.path: unknown_attrs(instance) for instance in ours}
for instance in ours:
    ok = instance not in failed and not unknown[instance.path]
    print(f"{'ok  ' if ok else 'FAIL'} {instance.path}")
for instance in failed:
    for log in logs[instance.path]:
        print(f"  {instance.path}: {log.event}: {log.attributes}", file=sys.stderr)
for path, problems in unknown.items():
    for problem in problems:
        print(f"  {path}: {problem}", file=sys.stderr)
sys.exit(1 if failed or any(unknown.values()) else 0)

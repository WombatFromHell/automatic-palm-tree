#!/usr/bin/env python3
"""Parse inference documents and build the engine invocation.

The module also exposes discovery and loading helpers for fragment writers.  The CLI's
--print mode exposes the same invocation that the normal exec path uses.
"""

import argparse
import json
import os
import shlex
import sys
from pathlib import Path

import yaml


class DocumentError(Exception):
    """A document or discovery error with the offending path in its message."""


def _error(path, message):
    raise DocumentError(f"{path}: {message}")

_DOCUMENT_SUFFIXES = (".yaml", ".yml", ".json")


def _parse(path):
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        raise DocumentError(f"{path}: {error}") from error

    try:
        if path.suffix in (".yaml", ".yml"):
            document = yaml.safe_load(text)
            if isinstance(document, dict) and isinstance(document.get("serveArgs"), str):
                try:
                    document["serveArgs"] = shlex.split(document["serveArgs"])
                except ValueError as error:
                    raise DocumentError(f"{path}: .serveArgs: {error}") from error
            return document
        if path.suffix == ".json":
            return json.loads(text)
    except (json.JSONDecodeError, yaml.YAMLError) as error:
        raise DocumentError(f"{path}: {error}") from error
    _error(path, "expected a .yaml, .yml or .json document")


def _serve_args(document, path):
    serve_args = document.get("serveArgs", [])
    if not isinstance(serve_args, list) or not all(
        isinstance(argument, str) for argument in serve_args
    ):
        _error(path, ".serveArgs must be an array of strings")
    return serve_args


def _environment_value(path, key, value):
    if value is None:
        # Match jq -r's existing null spelling for compatibility.
        return "null"
    if isinstance(value, str):
        return value
    # JSON/YAML booleans use the same lowercase spelling as jq's -r output.
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    _error(path, f".env.{key} must be a scalar value")


def _model_and_port(document, path, port_default):
    if not isinstance(document, dict):
        _error(path, "top level must be a mapping")
    model = document.get("model")
    if not isinstance(model, str) or not model.strip():
        _error(path, ".model must be a non-empty string")
    port = document.get("port")
    # bool is an int subclass in Python, but is not a valid port override.
    if isinstance(port, bool) or not isinstance(port, int) or port <= 0:
        port = port_default
    return model, port


def _normalize(document, path, port_default, engine_dir):
    model, port = _model_and_port(document, path, port_default)

    serve_args = _serve_args(document, path)
    serve_args = [
        os.path.join(str(engine_dir), argument[len("engine:") :])
        if argument.startswith("engine:")
        else argument
        for argument in serve_args
    ]

    environment = document.get("env", {})
    if not isinstance(environment, dict):
        _error(path, ".env must be a mapping")
    normalized_env = {}
    for key, value in environment.items():
        if not isinstance(key, str) or not key or "=" in key or "\0" in key:
            _error(path, f".env has an invalid key: {key}")
        normalized_value = _environment_value(path, key, value)
        if "\0" in normalized_value:
            _error(path, f".env.{key} contains a NUL byte")
        normalized_env[key] = normalized_value

    return {
        "model": model,
        "port": port,
        "serveArgs": serve_args,
        "env": normalized_env,
    }


def load_document(path, port_default, engine_dir):
    """Load and normalize one YAML or JSON document."""
    path = Path(path)
    return _normalize(_parse(path), path, port_default, engine_dir)


def _context_capability(arguments):
    context = None
    for index, argument in enumerate(arguments):
        if argument not in ("-c", "--ctx-size", "--ctx"):
            continue
        # Space-separated flags only (TASK-d7225ff6470e): the `--ctx-size=4096`
        # form yields no capability, by deliberate rule, not oversight.
        # The last occurrence wins, even when its value is invalid.
        context = None
        if index + 1 == len(arguments):
            continue
        try:
            value = int(arguments[index + 1])
        except (TypeError, ValueError):
            continue
        if value > 0:
            context = value
    return context


def load_routing_document(
    path, port_default, extra_args=(), default_max_tokens=None
):
    """Load model, port, and optional context/max-token routing fields.

    The port rule matches the engine wrapper: a positive int overrides the default,
    anything else (including bools) is the default. Max tokens precedence is document
    maxTokens, then the consumer default, then 25% of the resolved context window.
    """
    path = Path(path)
    document = _parse(path)
    model, port = _model_and_port(document, path, port_default)
    context_window = _optional_limit(document, path, "contextWindow")
    max_tokens = _optional_limit(document, path, "maxTokens")
    if default_max_tokens is not None and (
        isinstance(default_max_tokens, bool)
        or not isinstance(default_max_tokens, int)
        or default_max_tokens <= 0
    ):
        _error(path, "default max tokens must be a positive integer")
    result = {"model": model, "port": port}
    context = (
        context_window
        if context_window is not None
        else _context_capability(_serve_args(document, path) + list(extra_args))
    )
    if max_tokens is None:
        max_tokens = default_max_tokens
    if max_tokens is None and context is not None:
        max_tokens = max(1, context // 4)
    if context is not None:
        result["capabilities"] = {"context": context}
    metadata = {}
    if context is not None:
        metadata["context_window"] = context
    if max_tokens is not None:
        metadata["max_tokens"] = max_tokens
    if metadata:
        result["metadata"] = metadata
    if max_tokens is not None:
        result["filters"] = {"setParams": {"max_tokens": max_tokens}}
    return result


def _optional_limit(document, path, key):
    if key not in document:
        return None
    value = document[key]
    if isinstance(value, bool) or not isinstance(value, int) or value <= 0:
        _error(path, f".{key} must be a positive integer")
    return value


def _without_caps(text):
    # None marks unparseable or unexpected shape: the caller treats it as
    # "changed" and rewrites, instead of crashing on a corrupt old fragment.
    try:
        parsed = json.loads(text)
    except (json.JSONDecodeError, TypeError):
        return None
    if not isinstance(parsed, dict):
        return None
    models = parsed.get("models", {})
    if not isinstance(models, dict):
        return None
    for entry in models.values():
        if not isinstance(entry, dict):
            return None
        entry.pop("capabilities", None)
    return json.dumps(models, sort_keys=True)


def _write_fragment(out_path, fragment, suppress_capabilities_only=False):
    try:
        old = out_path.read_text() if out_path.exists() else ("{}" if suppress_capabilities_only else "")
    except (OSError, UnicodeError):
        # An unreadable or non-UTF-8 old fragment is "changed": rewrite it.
        old = None
    if suppress_capabilities_only:
        old_compare = _without_caps(old) if old is not None else None
        new_compare = _without_caps(fragment)
        # Unparseable old content (None) is "changed": rewrite it.
        unchanged = (
            old_compare is not None
            and new_compare is not None
            and new_compare == old_compare
        )
    else:
        unchanged = old == fragment
    if unchanged:
        return False
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_path.with_name(f".{out_path.stem}.{os.getpid()}.yaml")
    tmp.write_text(fragment)
    tmp.replace(out_path)
    return True


def _load_radiance_text(text, what, report):
    try:
        document = yaml.safe_load(text) or {}
    except Exception as error:
        report(f"{what}: {error}")
        return {}
    if not isinstance(document, dict):
        report(f"{what}: not a mapping")
        return {}
    return document


def _dict_or_empty(value, what, report):
    # Absent (None) is a silent fallback; a present non-mapping is reported
    # and falls back the same way, so nested wrong shapes never crash.
    if value is None:
        return {}
    if isinstance(value, dict):
        return value
    report(f"{what}: not a mapping")
    return {}


def _routing_entry(name, *, keep, systemctl, unit, ttl, proxy):
    return {
        "cmd": f"{keep} {name}",
        "cmdStop": f"{systemctl} --user stop {unit}{name}.service",
        "proxy": proxy,
        "ttl": ttl,
    }


def _write_radiance_fragment(
    *, config_dir, out_path, keep, systemctl, unit, ttl, report, extra_docs
):
    config_dir = Path(config_dir)
    out_path = Path(out_path)
    if extra_docs is not None and not isinstance(extra_docs, dict):
        _error(out_path, "extra_docs must be a mapping")
    nix_docs = extra_docs or {}
    documents = {}
    first_seen = {}
    if config_dir.is_dir():
        for path in sorted(config_dir.glob("*.y*ml")):
            try:
                text = path.read_text()
            except (OSError, UnicodeError) as error:
                report(f"{path.name}: {error}")
                continue
            if path.stem in documents:
                report(
                    f"{path.name}: duplicate stem {path.stem!r}; keeping {first_seen[path.stem]}"
                )
                continue
            first_seen[path.stem] = path.name
            documents[path.stem] = _load_radiance_text(text, path.name, report)

    entries = {}
    for name in sorted(set(documents) | set(nix_docs)):
        document = (
            documents[name]
            if name in documents and documents[name]
            else _load_radiance_text(nix_docs.get(name, ""), name, report)
        )
        server = _dict_or_empty(document.get("server"), f"{name}.server", report)
        models = _dict_or_empty(document.get("models"), f"{name}.models", report)
        base_entry = _routing_entry(
            name,
            keep=keep,
            systemctl=systemctl,
            unit=unit,
            ttl=ttl,
            proxy=f"http://{server.get('host', '127.0.0.1')}:{server.get('port', 8000)}",
        )
        for served in list(models) or [name]:
            if served in entries:
                report(f"{served} is claimed by two documents")
                continue
            entry = dict(base_entry)
            served_model = _dict_or_empty(models.get(served), f"{name}.models.{served}", report)
            context = served_model.get("max-model-len")
            if isinstance(context, int) and not isinstance(context, bool) and context > 0:
                entry["capabilities"] = {"context": context}
            entries[served] = entry

    fragment = json.dumps({"models": entries}, sort_keys=True)
    return _write_fragment(out_path, fragment, suppress_capabilities_only=True)


def write_routing_fragment(
    *,
    config_dir,
    out_path,
    default_port,
    extra_args,
    keep,
    systemctl,
    unit,
    ttl,
    report,
    default_max_tokens=None,
    format="repo",
    extra_docs=None,
):
    """Render a llama-swap fragment using the selected backend's routing policy."""
    if format == "radiance":
        return _write_radiance_fragment(
            config_dir=config_dir,
            out_path=out_path,
            keep=keep,
            systemctl=systemctl,
            unit=unit,
            ttl=ttl,
            report=report,
            extra_docs=extra_docs,
        )
    if format != "repo":
        raise DocumentError(f"unknown fragment format {format!r}")

    config_dir = Path(config_dir)
    out_path = Path(out_path)
    documents = discover_documents(config_dir) if config_dir.is_dir() else {}
    entries = {}
    for stem, path in documents.items():
        try:
            document = load_routing_document(
                path, default_port, extra_args, default_max_tokens
            )
        except DocumentError as error:
            report(error)
            continue
        entry = _routing_entry(
            stem,
            keep=keep,
            systemctl=systemctl,
            unit=unit,
            ttl=ttl,
            proxy=f"http://127.0.0.1:{document['port']}",
        )
        for key in ("capabilities", "metadata", "filters"):
            if key in document:
                entry[key] = document[key]
        entries[stem] = entry
    fragment = yaml.safe_dump(
        {"models": entries},
        sort_keys=True,
        default_flow_style=False,
        width=10**9,
    )
    return _write_fragment(out_path, fragment)


def document_path(config_dir, instance):
    """Find one instance, refusing ambiguous YAML/JSON stems."""
    config_dir = Path(config_dir)
    paths = [config_dir / f"{instance}{suffix}" for suffix in _DOCUMENT_SUFFIXES]
    found = [path for path in paths if path.is_file()]
    if len(found) > 1:
        raise DocumentError(
            " and ".join(str(path) for path in found)
            + f": duplicate instance stem {instance!r}"
        )
    if found:
        return found[0]
    raise DocumentError(
        f"{config_dir}: no config for {instance} "
        f"(expected {' or '.join(path.name for path in paths)})"
    )


def discover_documents(config_dir):
    """Return {instance stem: path} for all documents, rejecting duplicates."""
    config_dir = Path(config_dir)
    try:
        paths = sorted(config_dir.iterdir())
    except OSError as error:
        raise DocumentError(f"{config_dir}: {error}") from error

    documents = {}
    for path in paths:
        if path.suffix not in _DOCUMENT_SUFFIXES or not path.is_file():
            continue
        stem = path.stem
        if stem in documents:
            raise DocumentError(
                f"{documents[stem]} and {path}: duplicate instance stem {stem!r}"
            )
        documents[stem] = path
    return documents


def load_instance(config_dir, instance, port_default, engine_dir):
    return load_document(
        document_path(config_dir, instance), port_default, engine_dir
    )


def build_invocation(document, engine, command_args=(), extra_args=()):
    """Build argv and the document-provided environment for exec or --print."""
    return {
        "command": [
            engine,
            *command_args,
            "--model",
            document["model"],
            "--port",
            str(document["port"]),
            *document["serveArgs"],
            *extra_args,
        ],
        "env": document["env"],
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("instance")
    parser.add_argument("--config-dir", required=True)
    parser.add_argument("--port-default", required=True, type=int)
    parser.add_argument("--engine-dir", required=True)
    parser.add_argument("--engine", required=True)
    parser.add_argument("--pre-exec", default="")
    parser.add_argument("--shell", default="bash")
    parser.add_argument("--command-arg", action="append", default=[])
    parser.add_argument("--extra-arg", action="append", default=[])
    parser.add_argument("--print", dest="print_invocation", action="store_true")
    args = parser.parse_args(argv)

    try:
        document = load_instance(
            args.config_dir, args.instance, args.port_default, args.engine_dir
        )
        invocation = build_invocation(
            document, args.engine, args.command_arg, args.extra_arg
        )
        if args.print_invocation:
            print(json.dumps(invocation, sort_keys=True))
            return 0
        environment = os.environ.copy()
        environment.update(invocation["env"])
        if args.pre_exec:
            os.execvpe(
                args.shell,
                [
                    args.shell,
                    "-c",
                    args.pre_exec + '\nexec "$@"',
                    "inference-router",
                    *invocation["command"],
                ],
                environment,
            )
        os.execvpe(invocation["command"][0], invocation["command"], environment)
    except (DocumentError, OSError) as error:
        print(f"inference-router: {error}", file=sys.stderr)
        return 1
    return 0


def fragment_main(argv):
    parser = argparse.ArgumentParser(description="Write a routing fragment.")
    parser.add_argument("--config-dir", required=True)
    parser.add_argument("--out-path", required=True)
    parser.add_argument("--port-default", required=True, type=int)
    parser.add_argument("--extra-arg", action="append", default=[])
    parser.add_argument("--keep", required=True)
    parser.add_argument("--systemctl", required=True)
    parser.add_argument("--unit", required=True)
    parser.add_argument("--ttl", required=True, type=int)
    parser.add_argument("--default-max-tokens", type=int)
    parser.add_argument("--format", default="repo")
    parser.add_argument("--extra-docs", default="{}")
    parser.add_argument("--name", default="inference-router-fragment")
    args = parser.parse_args(argv)

    def report(error):
        print(f"{args.name}: {error}", file=sys.stderr)

    try:
        write_routing_fragment(
            config_dir=args.config_dir,
            out_path=args.out_path,
            default_port=args.port_default,
            extra_args=args.extra_arg,
            keep=args.keep,
            systemctl=args.systemctl,
            unit=args.unit,
            ttl=args.ttl,
            report=report,
            default_max_tokens=args.default_max_tokens,
            format=args.format,
            extra_docs=json.loads(args.extra_docs),
        )
    except (DocumentError, OSError, json.JSONDecodeError) as error:
        report(error)
        return 1
    return 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--write-fragment":
        raise SystemExit(fragment_main(sys.argv[2:]))
    raise SystemExit(main())

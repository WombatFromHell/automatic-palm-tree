import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

APP = sys.argv[1]


def run_cli(config_dir, instance, *extra):
    return subprocess.run(
        [
            sys.executable,
            APP,
            instance,
            "--config-dir", str(config_dir),
            "--port-default", "9938",
            "--engine-dir", "/engine/bin",
            "--engine", "/engine/bin/llama-server",
            "--print",
            *extra,
        ],
        text=True,
        capture_output=True,
    )


def load_app():
    spec = importlib.util.spec_from_file_location("inference_router", APP)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


app = load_app()


class Contract(unittest.TestCase):
    def test_yaml_builds_command_and_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "demo.yaml").write_text("""model: /models/demo.gguf
port: 9938
serveArgs:
  - --ctx-size
  - \"131072\"
  - engine:draft/vocab.bin
env:
  ARENA_MB: 8192
  DEBUG: true
  NULL_VALUE: null
""")
            result = run_cli(
                root,
                "demo",
                "--command-arg", "serve",
                "--extra-arg=--bind",
                "--extra-arg=0.0.0.0",
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            invocation = json.loads(result.stdout)
            self.assertEqual(
                invocation["command"],
                [
                    "/engine/bin/llama-server",
                    "serve",
                    "--model", "/models/demo.gguf",
                    "--port", "9938",
                    "--ctx-size", "131072",
                    "/engine/bin/draft/vocab.bin",
                    "--bind", "0.0.0.0",
                ],
            )
            self.assertEqual(
                invocation["env"],
                {"ARENA_MB": "8192", "DEBUG": "true", "NULL_VALUE": "null"},
            )

    def test_yaml_serve_args_accepts_a_command_string(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "demo.yaml").write_text("""model: /m
serveArgs: |
  --ctx-size 131072 --ple 'engine:side car.json'
""")
            result = run_cli(root, "demo")
            self.assertEqual(result.returncode, 0, result.stderr)
            invocation = json.loads(result.stdout)
            self.assertEqual(
                invocation["command"],
                [
                    "/engine/bin/llama-server",
                    "--model", "/m",
                    "--port", "9938",
                    "--ctx-size", "131072",
                    "--ple", "/engine/bin/side car.json",
                ],
            )


    def test_json_is_backup_and_invalid_port_uses_default(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for port in (1.5, True, 0, -1, "9938"):
                (root / "demo.json").write_text(json.dumps({
                    "model": "/models/demo.gguf",
                    "port": port,
                }))
                result = run_cli(root, "demo")
                self.assertEqual(result.returncode, 0, result.stderr)
                invocation = json.loads(result.stdout)
                self.assertEqual(
                    invocation["command"],
                    [
                        "/engine/bin/llama-server",
                        "--model", "/models/demo.gguf",
                        "--port", "9938",
                    ],
                )
                self.assertEqual(invocation["env"], {})

    def test_invalid_documents_name_the_path(self):
        cases = {
            "list.yaml": "- model\n",
            "missing.yaml": "port: 9938\n",
            "empty.yaml": "model: \"\"\n",
            "args.yaml": "model: /m\nserveArgs: 42\n",
            "arg-item.yaml": "model: /m\nserveArgs: [1]\n",
            "bad-quote.yaml": "model: /m\nserveArgs: |\n  'unterminated\n",
            "json-string.json": "{\"model\": \"/m\", \"serveArgs\": \"--foo bar\"}\n",
            "env.yaml": "model: /m\nenv: []\n",
            "env-value.yaml": "model: /m\nenv:\n  BAD:\n    nested: value\n",
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, text in cases.items():
                (root / name).write_text(text)
                result = run_cli(root, name.rsplit(".", 1)[0])
                self.assertNotEqual(result.returncode, 0, name)
                self.assertIn(name, result.stderr)

    def test_duplicate_stems_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "demo.yaml").write_text("model: /yaml\n")
            (root / "demo.json").write_text("{\"model\": \"/json\"}\n")
            result = run_cli(root, "demo")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("demo.yaml", result.stderr)
            self.assertIn("demo.json", result.stderr)

            module = app
            with self.assertRaises(module.DocumentError):
                module.discover_documents(root)

    def test_routing_document_uses_only_model_and_port(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "demo.yaml").write_text("model: /models/demo.gguf\nport: 9101\n")
            self.assertEqual(
                module.load_routing_document(root / "demo.yaml", 9938),
                {"model": "/models/demo.gguf", "port": 9101},
            )
            (root / "demo.json").write_text(json.dumps({"model": "/m", "port": True}))
            self.assertEqual(
                module.load_routing_document(root / "demo.json", 9938),
                {"model": "/m", "port": 9938},
            )
            (root / "bad.yaml").write_text("port: 9938\n")
            with self.assertRaises(module.DocumentError):
                module.load_routing_document(root / "bad.yaml", 9938)

    def test_routing_document_context_edge_cases(self):
        module = app
        cases = [
            ("missing", ["--ctx-size"], [], None),
            ("zero", ["--ctx-size", "0"], [], None),
            ("negative", ["--ctx", "-1"], [], None),
            ("invalid-last", ["--ctx-size", "4096", "--ctx", "bad"], [], None),
            ("global-invalid", ["--ctx-size", "4096"], ["--ctx-size", "bad"], None),
            ("last", ["--ctx-size", "4096", "--ctx", "8192"], [], 8192),
            ("global", ["--ctx-size", "4096"], ["--ctx", "32768"], 32768),
            ("short", ["-c", "131072"], [], 131072),
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, serve_args, extra_args, expected in cases:
                path = root / f"{name}.json"
                path.write_text(json.dumps({"model": "/m", "serveArgs": serve_args}))
                document = module.load_routing_document(path, 9938, extra_args)
                if expected is None:
                    self.assertNotIn("capabilities", document, name)
                    self.assertNotIn("metadata", document, name)
                    self.assertNotIn("filters", document, name)
                else:
                    tokens = max(1, expected // 4)
                    self.assertEqual(document["capabilities"], {"context": expected}, name)
                    self.assertEqual(
                        document["metadata"],
                        {"context_window": expected, "max_tokens": tokens},
                        name,
                    )
                    self.assertEqual(
                        document["filters"], {"setParams": {"max_tokens": tokens}}, name
                    )

    def test_routing_document_max_tokens_default_and_overrides(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            default_path = root / "default.yaml"
            default_path.write_text(
                "model: /m\nserveArgs: [-c, \"131072\"]\n"
            )
            self.assertEqual(
                module.load_routing_document(default_path, 9938),
                {
                    "model": "/m",
                    "port": 9938,
                    "capabilities": {"context": 131072},
                    "metadata": {
                        "context_window": 131072,
                        "max_tokens": 32768,
                    },
                    "filters": {"setParams": {"max_tokens": 32768}},
                },
            )
            self.assertEqual(
                module.load_routing_document(
                    default_path, 9938, default_max_tokens=16384
                ),
                {
                    "model": "/m",
                    "port": 9938,
                    "capabilities": {"context": 131072},
                    "metadata": {
                        "context_window": 131072,
                        "max_tokens": 16384,
                    },
                    "filters": {"setParams": {"max_tokens": 16384}},
                },
            )
            override_path = root / "override.yaml"
            override_path.write_text(
                "model: /m\nserveArgs: [-c, \"131072\"]\nmaxTokens: 4096\n"
            )
            self.assertEqual(
                module.load_routing_document(
                    override_path, 9938, default_max_tokens=16384
                ),
                {
                    "model": "/m",
                    "port": 9938,
                    "capabilities": {"context": 131072},
                    "metadata": {
                        "context_window": 131072,
                        "max_tokens": 4096,
                    },
                    "filters": {"setParams": {"max_tokens": 4096}},
                },
            )

    def test_routing_document_limits_emit_llama_swap_fields(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "demo.yaml"
            path.write_text(
                "model: /m\nserveArgs: [--ctx, \"4096\"]\n"
                "contextWindow: 131072\nmaxTokens: 32768\n"
            )
            self.assertEqual(
                module.load_routing_document(path, 9938),
                {
                    "model": "/m",
                    "port": 9938,
                    "capabilities": {"context": 131072},
                    "metadata": {
                        "context_window": 131072,
                        "max_tokens": 32768,
                    },
                    "filters": {"setParams": {"max_tokens": 32768}},
                },
            )

    def test_routing_document_rejects_invalid_limits(self):
        module = app
        cases = [
            "model: /m\ncontextWindow: 0\n",
            "model: /m\ncontextWindow: true\n",
            "model: /m\nmaxTokens: -1\n",
            "model: /m\nmaxTokens: \"32768\"\n",
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for index, text in enumerate(cases):
                path = root / f"bad{index}.yaml"
                path.write_text(text)
                with self.assertRaises(module.DocumentError, msg=text):
                    module.load_routing_document(path, 9938)

    def test_write_routing_fragment_is_idempotent(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cfg_dir = root / "cfg"
            cfg_dir.mkdir()
            (cfg_dir / "demo.yaml").write_text(
                "model: /m\nmaxTokens: 4096\n"
            )
            out = root / "frag" / "demo.yaml"
            errors = []
            kwargs = dict(
                config_dir=cfg_dir,
                out_path=out,
                default_port=9938,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="demo-server@",
                ttl=300,
                report=errors.append,
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            self.assertEqual(errors, [])
            self.assertTrue(module.write_routing_fragment(**kwargs) is False)
            text = out.read_text()
            self.assertTrue(text.startswith("models:\n"), text)
            self.assertIn("\n  demo:\n", text)
            self.assertIn("\n    cmd: /keep demo\n", text)
            rendered = yaml.safe_load(text)
            self.assertEqual(
                rendered["models"]["demo"],
                {
                    "cmd": "/keep demo",
                    "cmdStop": "/systemctl --user stop demo-server@demo.service",
                    "proxy": "http://127.0.0.1:9938",
                    "ttl": 300,
                    "metadata": {"max_tokens": 4096},
                    "filters": {"setParams": {"max_tokens": 4096}},
                },
            )


    def test_fragment_cli_writes_repo_fragment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "cfg"
            config_dir.mkdir()
            (config_dir / "demo.yaml").write_text("model: /m\nmaxTokens: 4096\n")
            out = root / "frag" / "demo.yaml"
            result = subprocess.run(
                [
                    sys.executable,
                    APP,
                    "--write-fragment",
                    "--config-dir", str(config_dir),
                    "--out-path", str(out),
                    "--port-default", "9938",
                    "--keep", "/keep",
                    "--systemctl", "/systemctl",
                    "--unit", "demo-server@",
                    "--ttl", "300",
                    "--name", "demo-router-config",
                ],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(
                yaml.safe_load(out.read_text())["models"]["demo"],
                {
                    "cmd": "/keep demo",
                    "cmdStop": "/systemctl --user stop demo-server@demo.service",
                    "proxy": "http://127.0.0.1:9938",
                    "ttl": 300,
                    "metadata": {"max_tokens": 4096},
                    "filters": {"setParams": {"max_tokens": 4096}},
                },
            )


    def test_radiance_fragment_preserves_native_contract(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "demo.yml").write_text("""server:
  host: 127.0.0.1
  port: 9935
models:
  demo:
    model: /m.rad
    max-model-len: 32768
""")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir,
                out_path=out,
                default_port=8000,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="radiance-server@",
                ttl=300,
                report=errors.append,
                format="radiance",
                extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            expected = {
                "models": {
                    "demo": {
                        "cmd": "/keep demo",
                        "cmdStop": "/systemctl --user stop radiance-server@demo.service",
                        "proxy": "http://127.0.0.1:9935",
                        "ttl": 300,
                        "capabilities": {"context": 32768},
                    }
                }
            }
            self.assertEqual(out.read_text(), json.dumps(expected, sort_keys=True))
            self.assertEqual(errors, [])
            self.assertFalse(module.write_routing_fragment(**kwargs))

    def test_radiance_fragment_preserves_invalid_and_fallback_policies(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "broken.yml").write_text("not: [valid\n")
            (config_dir / "empty.yaml").write_text("")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir,
                out_path=out,
                default_port=8000,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="radiance-server@",
                ttl=300,
                report=errors.append,
                format="radiance",
                extra_docs={
                    "empty": "server:\n  port: 9001\nmodels:\n  empty:\n    max-model-len: 1000\n"
                },
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            expected = {
                "models": {
                    "broken": {
                        "cmd": "/keep broken",
                        "cmdStop": "/systemctl --user stop radiance-server@broken.service",
                        "proxy": "http://127.0.0.1:8000",
                        "ttl": 300,
                    },
                    "empty": {
                        "cmd": "/keep empty",
                        "cmdStop": "/systemctl --user stop radiance-server@empty.service",
                        "proxy": "http://127.0.0.1:9001",
                        "ttl": 300,
                        "capabilities": {"context": 1000},
                    },
                }
            }
            self.assertEqual(out.read_text(), json.dumps(expected, sort_keys=True))
            self.assertEqual(len(errors), 1)
            self.assertIn("broken.yml", errors[0])

    def test_radiance_fragment_stem_not_a_model_key(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "bundle.yml").write_text("""server:
  host: 127.0.0.1
  port: 9935
models:
  alpha:
    max-model-len: 8192
  beta:
    max-model-len: 16384
""")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir,
                out_path=out,
                default_port=8000,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="radiance-server@",
                ttl=300,
                report=errors.append,
                format="radiance",
                extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            expected = {
                "models": {
                    "alpha": {
                        "cmd": "/keep bundle",
                        "cmdStop": "/systemctl --user stop radiance-server@bundle.service",
                        "proxy": "http://127.0.0.1:9935",
                        "ttl": 300,
                        "capabilities": {"context": 8192},
                    },
                    "beta": {
                        "cmd": "/keep bundle",
                        "cmdStop": "/systemctl --user stop radiance-server@bundle.service",
                        "proxy": "http://127.0.0.1:9935",
                        "ttl": 300,
                        "capabilities": {"context": 16384},
                    },
                }
            }
            self.assertEqual(out.read_text(), json.dumps(expected, sort_keys=True))
            self.assertEqual(errors, [])

    def test_radiance_fragment_per_served_max_model_len(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "pair.yml").write_text("""server:
  port: 9936
models:
  pair:
    max-model-len: 4096
  other:
    max-model-len: 32768
""")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir,
                out_path=out,
                default_port=8000,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="radiance-server@",
                ttl=300,
                report=errors.append,
                format="radiance",
                extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            expected = {
                "models": {
                    "other": {
                        "cmd": "/keep pair",
                        "cmdStop": "/systemctl --user stop radiance-server@pair.service",
                        "proxy": "http://127.0.0.1:9936",
                        "ttl": 300,
                        "capabilities": {"context": 32768},
                    },
                    "pair": {
                        "cmd": "/keep pair",
                        "cmdStop": "/systemctl --user stop radiance-server@pair.service",
                        "proxy": "http://127.0.0.1:9936",
                        "ttl": 300,
                        "capabilities": {"context": 4096},
                    },
                }
            }
            self.assertEqual(out.read_text(), json.dumps(expected, sort_keys=True))
            self.assertEqual(errors, [])

    def test_radiance_fragment_suppresses_capabilities_only_rewrites(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            document = config_dir / "demo.yaml"
            document.write_text("""server:
  port: 9935
models:
  demo:
    max-model-len: 32768
""")
            out = root / "fragment" / "radiance.yaml"
            kwargs = dict(
                config_dir=config_dir,
                out_path=out,
                default_port=8000,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="radiance-server@",
                ttl=300,
                report=lambda error: None,
                format="radiance",
                extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            original = out.read_text()
            document.write_text(document.read_text().replace("32768", "65536"))
            self.assertFalse(module.write_routing_fragment(**kwargs))
            self.assertEqual(out.read_text(), original)


    def test_radiance_fragment_nested_wrong_shapes_fall_back(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "badmodels.yml").write_text("models: [x]\n")
            (config_dir / "badserver.yml").write_text("server: oops\n")
            (config_dir / "badserved.yml").write_text("models:\n  badserved: 42\n")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir,
                out_path=out,
                default_port=8000,
                extra_args=[],
                keep="/keep",
                systemctl="/systemctl",
                unit="radiance-server@",
                ttl=300,
                report=errors.append,
                format="radiance",
                extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            expected = {
                "models": {
                    name: {
                        "cmd": f"/keep {name}",
                        "cmdStop": f"/systemctl --user stop radiance-server@{name}.service",
                        "proxy": "http://127.0.0.1:8000",
                        "ttl": 300,
                    }
                    for name in ("badmodels", "badserver", "badserved")
                }
            }
            self.assertEqual(out.read_text(), json.dumps(expected, sort_keys=True))
            self.assertEqual(len(errors), 3)
            self.assertTrue(all("not a mapping" in error for error in errors), errors)

    def test_radiance_fragment_rejects_non_dict_extra_docs(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            kwargs = dict(
                config_dir=root, out_path=root / "out.yaml", default_port=8000,
                extra_args=[], keep="/keep", systemctl="/systemctl",
                unit="radiance-server@", ttl=300, report=lambda e: None,
                format="radiance",
            )
            for bad in ([], "x", 42):
                with self.assertRaises(module.DocumentError, msg=repr(bad)):
                    module.write_routing_fragment(**kwargs, extra_docs=bad)
            for bad_json in ("[]", '"x"'):
                result = subprocess.run(
                    [sys.executable, APP, "--write-fragment", "--config-dir", str(root),
                     "--out-path", str(root / "cli.yaml"), "--port-default", "9938",
                     "--keep", "/k", "--systemctl", "/s", "--unit", "u", "--ttl", "300",
                     "--format", "radiance", "--extra-docs", bad_json],
                    text=True, capture_output=True)
                self.assertEqual(result.returncode, 1, bad_json)
                self.assertNotIn("Traceback", result.stderr)

    def test_write_fragment_non_utf8_old_is_rewritten(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "fragment.yaml"
            out.write_bytes(b"\xff\xfe not utf-8")
            self.assertTrue(module._write_fragment(out, '{"models": {}}'))
            self.assertEqual(out.read_text(), '{"models": {}}')

    def test_radiance_unreadable_disk_doc_is_skipped(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "bad.yml").write_bytes(b"\xff\xfe not utf-8")
            (config_dir / "good.yaml").write_text("server:\n  port: 9935\n")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir, out_path=out, default_port=8000,
                extra_args=[], keep="/keep", systemctl="/systemctl",
                unit="radiance-server@", ttl=300, report=errors.append,
                format="radiance", extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            self.assertEqual(
                out.read_text(),
                json.dumps({"models": {"good": {
                    "cmd": "/keep good",
                    "cmdStop": "/systemctl --user stop radiance-server@good.service",
                    "proxy": "http://127.0.0.1:9935",
                    "ttl": 300,
                }}}, sort_keys=True),
            )
            self.assertEqual(len(errors), 1)
            self.assertIn("bad.yml", errors[0])

    def test_radiance_duplicate_stem_first_sorted_wins(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "a.yaml").write_text("server:\n  port: 1111\n")
            (config_dir / "a.yml").write_text("server:\n  port: 2222\n")
            out = root / "fragment" / "radiance.yaml"
            errors = []
            kwargs = dict(
                config_dir=config_dir, out_path=out, default_port=8000,
                extra_args=[], keep="/keep", systemctl="/systemctl",
                unit="radiance-server@", ttl=300, report=errors.append,
                format="radiance", extra_docs={},
            )
            self.assertTrue(module.write_routing_fragment(**kwargs))
            self.assertIn("http://127.0.0.1:1111", out.read_text())
            self.assertEqual(len(errors), 1)
            self.assertIn("duplicate", errors[0])
            self.assertIn("a.yml", errors[0])

    def test_yml_is_a_repo_format_document(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            yml = root / "demo.yml"
            yml.write_text('model: /m\nport: 9101\nserveArgs: ["--ctx-size", "4096"]\n')
            self.assertEqual(module.load_document(yml, 9938, "/engine")["model"], "/m")
            self.assertEqual(module.document_path(root, "demo"), yml)
            self.assertEqual(module.discover_documents(root), {"demo": yml})
            (root / "demo.yaml").write_text("model: /other\n")
            with self.assertRaises(module.DocumentError):
                module.discover_documents(root)
            with self.assertRaises(module.DocumentError):
                module.document_path(root, "demo")

    def test_env_scalar_edge_cases(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            good = root / "good.json"
            good.write_text(json.dumps({"model": "/m", "env": {"FLOAT": 1.5, "FALSE": False, "INT": 3}}))
            self.assertEqual(
                module.load_document(good, 9938, "/engine") ["env"],
                {"FLOAT": "1.5", "FALSE": "false", "INT": "3"},
            )
            for name, text in {
                "nul": '{"model": "/m", "env": {"BAD": "a\\u0000b"}}',
                "equals-key": '{"model": "/m", "env": {"A=B": "x"}}',
                "list-value": '{"model": "/m", "env": {"BAD": [1]}}',
            }.items():
                path = root / f"{name}.json"
                path.write_text(text)
                with self.assertRaises(module.DocumentError, msg=name):
                    module.load_document(path, 9938, "/engine")

    def test_discovery_and_instance_missing(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "afile").write_text("x")
            with self.assertRaises(module.DocumentError):
                module.discover_documents(root / "afile")
            with self.assertRaises(module.DocumentError):
                module.document_path(root, "missing")

    def test_invalid_default_max_tokens_and_unknown_format(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "demo.yaml"
            path.write_text("model: /m\n")
            for bad in (0, True, -1, "4096"):
                with self.assertRaises(module.DocumentError, msg=repr(bad)):
                    module.load_routing_document(path, 9938, default_max_tokens=bad)
            with self.assertRaises(module.DocumentError):
                module.write_routing_fragment(
                    config_dir=root, out_path=root / "out.yaml", default_port=9938,
                    extra_args=[], keep="/keep", systemctl="/systemctl",
                    unit="demo-server", ttl=300, report=lambda e: None, format="bogus",
                )

    def test_fragment_cli_rejects_bad_extra_docs_json(self):
        result = subprocess.run(
            [sys.executable, APP, "--write-fragment", "--config-dir", "/tmp",
             "--out-path", "/tmp/out.yaml", "--port-default", "9938", "--keep", "/k",
             "--systemctl", "/s", "--unit", "u", "--ttl", "300", "--extra-docs", "{bad"],
            text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)

    def test_ctx_size_equals_form(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for index, serve_args in enumerate([
                ["--ctx-size=4096"],
                ["--ctx=8192"],
                ["-c=131072"],
            ]):
                path = root / f"eq{index}.json"
                path.write_text(json.dumps({"model": "/m", "serveArgs": serve_args}))
                self.assertNotIn(
                    "capabilities", module.load_routing_document(path, 9938), serve_args
                )

    def test_write_fragment_rewrites_corrupt_or_non_dict_old(self):
        module = app
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config_dir = root / "radiance"
            config_dir.mkdir()
            (config_dir / "demo.yaml").write_text("server:\n  port: 9935\nmodels:\n  demo:\n    max-model-len: 32768\n")
            out = root / "fragment" / "radiance.yaml"
            out.parent.mkdir(parents=True)
            kwargs = dict(config_dir=config_dir, out_path=out, default_port=8000,
                           extra_args=[], keep="/keep", systemctl="/systemctl",
                           unit="radiance-server@", ttl=300, report=lambda e: None,
                           format="radiance", extra_docs={})
            for corrupt in ("not json", '{"models": []}', '{"models": {"demo": 42}}'):
                out.write_text(corrupt)
                self.assertTrue(module.write_routing_fragment(**kwargs), corrupt)
                self.assertIn('"demo"', out.read_text())

    def test_exec_path_with_pre_exec_receives_document_env(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "demo.yaml").write_text("model: /m\nenv:\n  DOC_VAR: from-doc\n")
            stub = root / "stub-engine"
            stub.write_text(
                f"#!/bin/sh\nprintf '%s\\n' \"$@\" > {root / 'argv.txt'}\n"
                f"printf '%s\\n%s\\n' \"$DOC_VAR\" \"$PREEXEC_MARKER\" > {root / 'env.txt'}\n"
            )
            stub.chmod(0o755)
            result = subprocess.run(
                [sys.executable, APP, "demo", "--config-dir", str(root),
                 "--port-default", "9938", "--engine-dir", "/engine", "--engine", str(stub),
                 "--pre-exec", "export PREEXEC_MARKER=from-pre-exec"],
                text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((root / "argv.txt").read_text().splitlines()[:4],
                             ["--model", "/m", "--port", "9938"])
            self.assertEqual((root / "env.txt").read_text().splitlines(),
                             ["from-doc", "from-pre-exec"])


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]])

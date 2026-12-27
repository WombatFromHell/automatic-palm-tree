import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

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

            module = load_app()
            with self.assertRaises(module.DocumentError):
                module.discover_documents(root)

    def test_routing_document_uses_only_model_and_port(self):
        module = load_app()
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
        module = load_app()
        cases = [
            ("missing", ["--ctx-size"], [], None),
            ("zero", ["--ctx-size", "0"], [], None),
            ("negative", ["--ctx", "-1"], [], None),
            ("invalid-last", ["--ctx-size", "4096", "--ctx", "bad"], [], None),
            ("global-invalid", ["--ctx-size", "4096"], ["--ctx-size", "bad"], None),
            ("last", ["--ctx-size", "4096", "--ctx", "8192"], [], 8192),
            ("global", ["--ctx-size", "4096"], ["--ctx", "32768"], 32768),
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, serve_args, extra_args, expected in cases:
                path = root / f"{name}.json"
                path.write_text(json.dumps({"model": "/m", "serveArgs": serve_args}))
                document = module.load_routing_document(path, 9938, extra_args)
                if expected is None:
                    self.assertNotIn("capabilities", document, name)
                else:
                    self.assertEqual(document["capabilities"], {"context": expected}, name)


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]])

"""Offline wheel and editable-app fixtures for dependency-resolution.sh."""
import json
import pathlib
import sys
import zipfile


def wheel(directory, name, version, requirements, editable=None, requires_python=">=3.10"):
    dist = name.replace("-", "_")
    filename = f"{dist}-{version}-py3-none-any.whl"
    info = f"{dist}-{version}.dist-info"
    files = {
        f"{info}/METADATA": (
            f"Metadata-Version: 2.3\nName: {name}\nVersion: {version}\n"
            f"Requires-Python: {requires_python}\n"
            + "".join(f"Requires-Dist: {req}\n" for req in requirements)
        ),
        f"{info}/WHEEL": "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
    }
    if editable:
        files[f"{dist}.pth"] = str(editable) + "\n"
    else:
        files[f"{dist}/__init__.py"] = ""
    files[f"{info}/RECORD"] = "".join(f"{p},,\n" for p in [*files, f"{info}/RECORD"])
    with zipfile.ZipFile(pathlib.Path(directory) / filename, "w") as output:
        for path, content in files.items():
            output.writestr(path, content)
    return filename


def project(path, name, requirements, requires_python=">=3.10", extra=""):
    path.mkdir(parents=True)
    module = path / name.replace("-", "_")
    module.mkdir()
    (module / "__init__.py").write_text('__version__ = "1.0.0"\n')
    (module / "hooks.py").touch()
    (path / "pyproject.toml").write_text(
        f'[project]\nname = "{name}"\nversion = "1.0.0"\n'
        f'requires-python = "{requires_python}"\n'
        f'dependencies = {json.dumps(requirements)}\n'
        '[build-system]\nrequires = []\nbuild-backend = "backend"\nbackend-path = ["."]\n'
        + extra
    )
    backend = pathlib.Path(__file__).read_text().split("\n\ndef project(", 1)[0]
    (path / "backend.py").write_text(
        backend
        + f'''
def build_wheel(wheel_directory, config_settings=None, metadata_directory=None):
    return wheel(wheel_directory, {name!r}, "1.0.0", {requirements!r}, requires_python={requires_python!r})

def build_editable(wheel_directory, config_settings=None, metadata_directory=None):
    return wheel(wheel_directory, {name!r}, "1.0.0", {requirements!r},
                 pathlib.Path.cwd(), requires_python={requires_python!r})
'''
    )


def generate(root, python_range):
    wheels = root / "wheels"
    wheels.mkdir()
    wheel(wheels, "python-dateutil", "2.9.0.post0", [])
    wheel(wheels, "python-dateutil", "4.0.0", [])
    wheel(wheels, "holidays", "0.109", ["python-dateutil>=2.9.0.post0,<3"])
    wheel(wheels, "holidays", "0.110", ["python-dateutil>=4,<5"])
    wheel(wheels, "botocore", "1.44.19", ["python-dateutil>=2.1,<3"])
    wheel(wheels, "linux-only", "1.0", [])
    # Without the upstream UV source this index version would be selected.
    wheel(wheels, "frappe-flow", "1.1", [])

    project(root / "git-source", "fixture-git", [])
    project(
        root / "bench/apps/frappe", "frappe",
        ["python-dateutil<3", "botocore", "frappe-flow<2",
         "linux-only; sys_platform == 'linux'", "unavailable; sys_platform == 'win32'"],
        python_range,
        '\n[tool.uv.sources]\nfrappe-flow = {path = "flow/harness", editable = true}\n',
    )
    project(root / "bench/apps/frappe/flow/harness", "frappe-flow", [])
    project(root / "bench/apps/erpnext", "erpnext", ["holidays~=0.87"])
    project(root / "bench/apps/hrms", "hrms", ["linux-only"])
    project(root / "bench/apps/custom_reports", "custom_reports", [
        f"fixture-git @ git+{(root / 'git-source').as_uri()}",
    ])
    project(root / "bench/apps/custom_connector", "custom_connector", ["holidays>=0.109"])
    project(root / "bench/apps/incompatible", "incompatible", ["holidays>=0.110"])
    project(root / "bench/apps/wrong_python", "wrong_python", [], ">=99")


if __name__ == "__main__":
    generate(pathlib.Path(sys.argv[1]), sys.argv[2])

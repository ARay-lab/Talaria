"""Talaria companion server."""

from importlib.metadata import PackageNotFoundError, version

try:
    __version__ = version("talaria-server")
except PackageNotFoundError:
    __version__ = "0.1.0"

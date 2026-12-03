"""Stats endpoints.

Each module in this package holds a group of endpoints, each one a function
decorated with @stat. Importing the package imports every module in it, so a
new file or a new function here shows up in the API, the catalog and the
stats page without other changes. The catalog lists the modules below first,
in this order, and any other module after them in alphabetical order.
"""
import importlib
import pkgutil

from .core import (MINUTES, REGISTRY, Bar, BarList, Calendar, Donut, Heatmap, Histogram, Line,
                   ParamError, Query, Stack, Stat, Tiles, View, run, stat, view_type)
from .groups import BY_KIND, GROUPS

FIRST = ["overview", "top", "taste", "habits", "skips", "items"]
HELPERS = {"core", "fields", "groups"}


def load():
    names = [m.name for m in pkgutil.iter_modules(__path__)
             if m.name not in HELPERS and not m.name.startswith("_")]
    for name in [*[n for n in FIRST if n in names], *sorted(n for n in names if n not in FIRST)]:
        importlib.import_module(f"{__name__}.{name}")


load()

__all__ = [
    "MINUTES", "REGISTRY", "Bar", "BarList", "Calendar", "Donut", "Heatmap", "Histogram", "Line",
    "ParamError", "Query", "Stack", "Stat", "Tiles", "View", "run", "stat", "view_type", "BY_KIND", "GROUPS",
]

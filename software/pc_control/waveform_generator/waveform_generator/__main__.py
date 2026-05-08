import sys
import os as _os

# Force pyqtgraph to use PySide6 so Qt DLLs don't conflict.
_os.environ.setdefault("PYQTGRAPH_QT_LIB", "PySide6")

# The repo root contains a stale GNU Radio "pyqtgraph/" directory that
# shadows the real installed package.  Remove it from sys.path, pre-cache
# the real pyqtgraph, then re-add the root so `services` etc. can be found.
_pkg_parent = _os.path.realpath(_os.path.dirname(_os.path.dirname(__file__)))
sys.path = [p for p in sys.path if _os.path.realpath(p) != _pkg_parent]
import pyqtgraph  # noqa: F401 – must be cached before re-adding _pkg_parent
sys.path.insert(0, _pkg_parent)

# Make ufisna_awg importable: software/ufisna_awg/ is three levels up from here.
_software = _os.path.realpath(_os.path.join(_pkg_parent, '..', '..', '..', 'software'))
if _os.path.isdir(_software) and _software not in sys.path:
    sys.path.insert(0, _software)

from PySide6.QtWidgets import QApplication
from .main_window import MainWindow


def main():
    app = QApplication(sys.argv)
    app.setApplicationName("UFIS-NA Waveform Designer")
    win = MainWindow()
    win.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()

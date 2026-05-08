from __future__ import annotations

from PySide6 import QtWidgets

from .constants import SAMPLE_RATE_HZ

CUSTOM_SWEEP_LABEL = "Custom Chirp…"


class CustomSweepDialog(QtWidgets.QDialog):
    def __init__(self, parent=None, sample_count: int = 4096):
        super().__init__(parent)
        self.setWindowTitle("Custom Chirp / Sweep")
        self.setModal(True)
        self.resize(380, 220)

        layout = QtWidgets.QVBoxLayout(self)
        form = QtWidgets.QFormLayout()

        self._name_edit = QtWidgets.QLineEdit("chirp")

        self._f0_spin = QtWidgets.QDoubleSpinBox()
        self._f0_spin.setRange(1e3, SAMPLE_RATE_HZ / 2)
        self._f0_spin.setDecimals(0)
        self._f0_spin.setValue(1e6)
        self._f0_spin.setSuffix(" Hz")

        self._f1_spin = QtWidgets.QDoubleSpinBox()
        self._f1_spin.setRange(1e3, SAMPLE_RATE_HZ / 2)
        self._f1_spin.setDecimals(0)
        self._f1_spin.setValue(10e6)
        self._f1_spin.setSuffix(" Hz")

        self._amp_spin = QtWidgets.QDoubleSpinBox()
        self._amp_spin.setRange(0.01, 10.0)
        self._amp_spin.setDecimals(2)
        self._amp_spin.setValue(5.0)
        self._amp_spin.setSuffix(" V")

        form.addRow("Name", self._name_edit)
        form.addRow("Start frequency", self._f0_spin)
        form.addRow("End frequency", self._f1_spin)
        form.addRow("Amplitude", self._amp_spin)
        layout.addLayout(form)

        buttons = QtWidgets.QDialogButtonBox(
            QtWidgets.QDialogButtonBox.Ok | QtWidgets.QDialogButtonBox.Cancel
        )
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)

    @property
    def start_frequency(self) -> float:
        return self._f0_spin.value()

    @property
    def end_frequency(self) -> float:
        return self._f1_spin.value()

    @property
    def amplitude(self) -> float:
        return self._amp_spin.value()

    @property
    def result_name(self) -> str:
        return self._name_edit.text().strip() or "chirp"

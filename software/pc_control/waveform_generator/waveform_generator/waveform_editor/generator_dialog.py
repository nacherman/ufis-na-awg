from __future__ import annotations

from typing import Dict

import numpy as np
from PySide6 import QtCore, QtWidgets

from services.generators import GENERATORS, generate_waveform

from .constants import MAX_SAMPLES, MIN_SAMPLES, SAMPLE_RATE_HZ
from .widgets import WaveformCanvas


class WaveformGeneratorDialog(QtWidgets.QDialog):
    """Reusable generator dialog for both the main editor and section editor."""

    def __init__(
        self,
        parent: QtWidgets.QWidget | None = None,
        *,
        channels: int = 1,
        default_name: str = "generated_waveform",
        sample_count: int = 4096,
    ):
        super().__init__(parent)
        self.setWindowTitle("Waveform Generator")
        self.setModal(True)
        self.resize(900, 700)

        self._channels = channels
        self.result_data: np.ndarray | None = None
        self.result_name: str = default_name

        layout = QtWidgets.QVBoxLayout(self)

        # Form controls --------------------------------------------------
        form = QtWidgets.QFormLayout()
        self.name_edit = QtWidgets.QLineEdit(default_name)

        self.generator_combo = QtWidgets.QComboBox()
        self.generator_combo.addItems(sorted(GENERATORS.keys()))

        self.sample_rate_spin = QtWidgets.QDoubleSpinBox()
        self.sample_rate_spin.setRange(1e6, SAMPLE_RATE_HZ)
        self.sample_rate_spin.setDecimals(1)
        self.sample_rate_spin.setValue(SAMPLE_RATE_HZ)
        self.sample_rate_spin.setSuffix(" Hz")

        self.samples_spin = QtWidgets.QSpinBox()
        self.samples_spin.setRange(MIN_SAMPLES, MAX_SAMPLES)
        self.samples_spin.setValue(int(np.clip(sample_count, MIN_SAMPLES, MAX_SAMPLES)))
        self.samples_spin.setSingleStep(64)

        form.addRow("Name", self.name_edit)
        form.addRow("Generator", self.generator_combo)
        form.addRow("Sample rate", self.sample_rate_spin)
        form.addRow("Samples", self.samples_spin)
        layout.addLayout(form)

        # Parameter inputs
        self.params_widget = QtWidgets.QWidget()
        self.params_layout = QtWidgets.QFormLayout(self.params_widget)
        layout.addWidget(self.params_widget)
        self._param_inputs: Dict[str, QtWidgets.QWidget] = {}

        # Preview canvas
        self.canvas = WaveformCanvas()
        self.canvas.set_interaction_mode("navigate")
        self.canvas.set_edit_mode("point")
        layout.addWidget(self.canvas, 1)

        # Buttons
        buttons = QtWidgets.QDialogButtonBox(QtWidgets.QDialogButtonBox.Ok | QtWidgets.QDialogButtonBox.Cancel)
        layout.addWidget(buttons)
        buttons.accepted.connect(self._accept)
        buttons.rejected.connect(self.reject)

        self.generator_combo.currentTextChanged.connect(self._rebuild_params)
        for spin in (self.sample_rate_spin, self.samples_spin):
            spin.valueChanged.connect(self._update_preview)

        self._rebuild_params()
        self._update_preview()

    # ------------------------------------------------------------------
    def _rebuild_params(self):
        while self.params_layout.count():
            item = self.params_layout.takeAt(0)
            if widget := item.widget():
                widget.deleteLater()
        self._param_inputs.clear()

        spec = GENERATORS[self.generator_combo.currentText()]
        for param in spec.parameters:
            widget: QtWidgets.QWidget
            if param.widget == "int":
                spin = QtWidgets.QSpinBox()
                spin.setRange(int(param.minimum or -1_000_000), int(param.maximum or 1_000_000))
                spin.setValue(int(param.default))
                widget = spin
            elif param.widget == "multiline":
                widget = QtWidgets.QPlainTextEdit(str(param.default))
                widget.setMaximumHeight(80)
            else:
                spin = QtWidgets.QDoubleSpinBox()
                spin.setRange(float(param.minimum or -1e12), float(param.maximum or 1e12))
                spin.setDecimals(6)
                spin.setValue(float(param.default))
                widget = spin

            if isinstance(widget, (QtWidgets.QSpinBox, QtWidgets.QDoubleSpinBox)):
                widget.valueChanged.connect(self._update_preview)
            elif isinstance(widget, QtWidgets.QPlainTextEdit):
                widget.textChanged.connect(self._update_preview)
            self._param_inputs[param.key] = widget
            self.params_layout.addRow(param.label, widget)

        self._update_preview()

    def _collect_params(self) -> Dict[str, float | int | str]:
        params: Dict[str, float | int | str] = {}
        for key, widget in self._param_inputs.items():
            if isinstance(widget, QtWidgets.QSpinBox):
                params[key] = widget.value()
            elif isinstance(widget, QtWidgets.QDoubleSpinBox):
                params[key] = widget.value()
            elif isinstance(widget, QtWidgets.QPlainTextEdit):
                params[key] = widget.toPlainText()
            else:
                params[key] = widget.text()
        return params

    def _update_preview(self):
        params = self._collect_params()
        generator_key = self.generator_combo.currentText()
        data = generate_waveform(
            generator_key,
            params,
            sample_rate=self.sample_rate_spin.value(),
            num_samples=self.samples_spin.value(),
            channels=self._channels,
        )
        self.canvas.set_data(data.copy(), self.sample_rate_spin.value())
        self.result_data = data

    def _accept(self):
        if self.result_data is None:
            self._update_preview()
        self.result_name = self.name_edit.text().strip() or "generated_waveform"
        self.accept()





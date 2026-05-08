from __future__ import annotations

from typing import Optional

import numpy as np
import pyqtgraph as pg
from PySide6 import QtCore, QtGui, QtWidgets

try:
    from ufisna_awg.client import AWGClient, AWGError, AWGProtocolError
    _AWG_AVAILABLE = True
except ImportError:
    _AWG_AVAILABLE = False
    AWGClient = None  # type: ignore[assignment,misc]

from .waveform_editor.constants import CHANNELS, SAMPLE_RATE_HZ, DEFAULT_SAMPLES, MIN_SAMPLES, MAX_SAMPLES
from .waveform_editor.model import WaveformModel
from .waveform_editor.widgets import WaveformCanvas
from .waveform_editor.generator_dialog import WaveformGeneratorDialog
from .waveform_editor.io import load_csv, save_csv, voltage_to_code, code_to_voltage

CHANNEL_COLORS = ["#1f77b4", "#ff7f0e", "#2ca02c", "#d62728"]
_MAGIC_EXPECTED = 0xDEA7FACE


class BoardConnectDialog(QtWidgets.QDialog):
    def __init__(self, host: str = "192.168.2.50", port: int = 33285,
                 timeout: float = 10.0, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Connect to AWG Board")
        self.resize(320, 160)
        layout = QtWidgets.QFormLayout(self)

        self._host = QtWidgets.QLineEdit(host)
        self._port = QtWidgets.QSpinBox()
        self._port.setRange(1, 65535)
        self._port.setValue(port)
        self._timeout = QtWidgets.QDoubleSpinBox()
        self._timeout.setRange(1.0, 60.0)
        self._timeout.setValue(timeout)
        self._timeout.setSuffix(" s")

        layout.addRow("Host / IP", self._host)
        layout.addRow("Port", self._port)
        layout.addRow("Timeout", self._timeout)

        buttons = QtWidgets.QDialogButtonBox(
            QtWidgets.QDialogButtonBox.Ok | QtWidgets.QDialogButtonBox.Cancel
        )
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addRow(buttons)

    @property
    def host(self) -> str:
        return self._host.text().strip()

    @property
    def port(self) -> int:
        return self._port.value()

    @property
    def timeout(self) -> float:
        return self._timeout.value()


class MainWindow(QtWidgets.QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("UFIS-NA Waveform Designer")
        self.resize(1400, 860)

        self._model = WaveformModel(channels=CHANNELS, samples=DEFAULT_SAMPLES)
        self._client: Optional[AWGClient] = None
        self._active_channel: int = 0
        self._capture_items: list = []
        self._poll_timer = QtCore.QTimer(self)
        self._poll_timer.timeout.connect(self._poll_status)

        self._build_ui()
        self._connect_signals()
        self._refresh_canvas()
        self._set_board_actions_enabled(False)

    # ------------------------------------------------------------------
    def _build_ui(self):
        tb = self.addToolBar("Main")
        tb.setMovable(False)

        def act(label, slot, shortcut=None, enabled=True):
            a = QtGui.QAction(label, self)
            a.triggered.connect(slot)
            if shortcut:
                a.setShortcut(shortcut)
            a.setEnabled(enabled)
            tb.addAction(a)
            return a

        act("New",       self._new,       "Ctrl+N")
        act("Load CSV",  self._load_csv,  "Ctrl+O")
        act("Save CSV",  self._save_csv,  "Ctrl+S")
        tb.addSeparator()
        act("Generate…", self._generate,  "Ctrl+G")
        tb.addSeparator()
        act("Connect…",  self._connect_board)
        self._upload_act = act("Upload",  self._upload,      "Ctrl+U", False)
        self._start_act  = act("Start",   self._board_start,  enabled=False)
        self._stop_act   = act("Stop",    self._board_stop,   enabled=False)
        self._swap_act   = act("Swap",    self._board_swap,   enabled=False)
        self._flush_act  = act("Flush",   self._board_flush,  enabled=False)

        splitter = QtWidgets.QSplitter(QtCore.Qt.Horizontal)
        self.setCentralWidget(splitter)

        # ---- left: canvas ----
        canvas_panel = QtWidgets.QWidget()
        canvas_vbox = QtWidgets.QVBoxLayout(canvas_panel)
        canvas_vbox.setContentsMargins(4, 4, 4, 4)

        ctrl_bar = QtWidgets.QHBoxLayout()
        ctrl_bar.addWidget(QtWidgets.QLabel("Active channel:"))
        self._ch_combo = QtWidgets.QComboBox()
        for i in range(CHANNELS):
            self._ch_combo.addItem(f"CH{i}")
        ctrl_bar.addWidget(self._ch_combo)
        ctrl_bar.addSpacing(16)
        ctrl_bar.addWidget(QtWidgets.QLabel("Interaction:"))
        self._mode_combo = QtWidgets.QComboBox()
        self._mode_combo.addItems(["Navigate", "Edit"])
        ctrl_bar.addWidget(self._mode_combo)
        ctrl_bar.addSpacing(8)
        ctrl_bar.addWidget(QtWidgets.QLabel("Draw:"))
        self._draw_combo = QtWidgets.QComboBox()
        self._draw_combo.addItems(["Point", "Line"])
        ctrl_bar.addWidget(self._draw_combo)
        ctrl_bar.addStretch()
        ctrl_bar.addWidget(QtWidgets.QLabel("Show:"))
        self._vis_checks: list[QtWidgets.QCheckBox] = []
        for i in range(CHANNELS):
            cb = QtWidgets.QCheckBox(f"CH{i}")
            cb.setChecked(True)
            cb.setStyleSheet(f"QCheckBox {{ color: {CHANNEL_COLORS[i]}; font-weight: bold; }}")
            cb.stateChanged.connect(
                lambda state, ch=i: self._canvas.set_channel_visible(ch, bool(state))
            )
            self._vis_checks.append(cb)
            ctrl_bar.addWidget(cb)
        canvas_vbox.addLayout(ctrl_bar)

        self._canvas = WaveformCanvas()
        canvas_vbox.addWidget(self._canvas, 1)
        splitter.addWidget(canvas_panel)

        # ---- right: tabbed panel ----
        right = QtWidgets.QWidget()
        right.setMinimumWidth(260)
        right.setMaximumWidth(320)
        right_vbox = QtWidgets.QVBoxLayout(right)
        right_vbox.setContentsMargins(4, 4, 8, 8)

        self._tabs = QtWidgets.QTabWidget()
        self._tabs.addTab(self._build_waveform_tab(), "Waveform")
        self._tabs.addTab(self._build_channels_tab(), "Channels")
        self._tabs.addTab(self._build_gain_tab(),     "Gain")
        self._tabs.addTab(self._build_trigger_tab(),  "Trigger")
        self._tabs.addTab(self._build_capture_tab(),  "Capture")
        self._tabs.addTab(self._build_slots_tab(),    "Slots")
        self._tabs.addTab(self._build_compiler_tab(), "Compiler")
        right_vbox.addWidget(self._tabs)
        splitter.addWidget(right)
        splitter.setStretchFactor(0, 1)
        splitter.setStretchFactor(1, 0)

        # ---- status bar ----
        self._cursor_label  = QtWidgets.QLabel("Ready")
        self._conn_label    = QtWidgets.QLabel("Not connected")
        self._conn_label.setStyleSheet("color: gray;")
        self._magic_label   = QtWidgets.QLabel("MAGIC ✗")
        self._magic_label.setStyleSheet("color: gray;")
        self._core1_label   = QtWidgets.QLabel("core1 ✗")
        self._core1_label.setStyleSheet("color: gray;")
        self._running_label = QtWidgets.QLabel("○ stopped")
        self._running_label.setStyleSheet("color: gray;")
        self._stats_label   = QtWidgets.QLabel("↑0  ✗0")
        sb = self.statusBar()
        sb.addWidget(self._cursor_label, 1)
        for lbl in (self._conn_label, self._magic_label,
                    self._core1_label, self._running_label, self._stats_label):
            sb.addPermanentWidget(lbl)

    # ------ tab builders ------

    def _build_waveform_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(w)
        self._name_edit = QtWidgets.QLineEdit("untitled_waveform")
        self._name_edit.textChanged.connect(lambda t: setattr(self._model, "name", t))
        self._samples_spin = QtWidgets.QSpinBox()
        self._samples_spin.setRange(MIN_SAMPLES, MAX_SAMPLES)
        self._samples_spin.setValue(DEFAULT_SAMPLES)
        self._samples_spin.setSingleStep(1000)
        self._samples_spin.valueChanged.connect(self._model.set_sample_count)
        self._samples_spin.valueChanged.connect(self._refresh_canvas)
        self._duration_label = QtWidgets.QLabel()
        form.addRow("Name",        self._name_edit)
        form.addRow("Samples",     self._samples_spin)
        form.addRow("Sample rate", QtWidgets.QLabel(f"{SAMPLE_RATE_HZ/1e6:.0f} MS/s"))
        form.addRow("Duration",    self._duration_label)

        clear_group = QtWidgets.QGroupBox("Clear")
        cv = QtWidgets.QVBoxLayout(clear_group)
        self._clear_val = QtWidgets.QDoubleSpinBox()
        self._clear_val.setRange(-10.0, 10.0)
        self._clear_val.setDecimals(2)
        self._clear_val.setSuffix(" V")
        cv.addWidget(self._clear_val)
        b1 = QtWidgets.QPushButton("Clear Active Channel")
        b1.clicked.connect(self._clear_channel)
        b2 = QtWidgets.QPushButton("Clear All Channels")
        b2.clicked.connect(self._clear_all)
        cv.addWidget(b1)
        cv.addWidget(b2)
        form.addRow(clear_group)
        return w

    def _build_channels_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(w)
        upload_group = QtWidgets.QGroupBox("Output channels (active waveform → selected outputs)")
        uv = QtWidgets.QVBoxLayout(upload_group)
        note = QtWidgets.QLabel(
            "UFIS: one waveform per buffer.\n"
            "Upload sends the active canvas channel\n"
            "to all checked hardware outputs at once."
        )
        note.setStyleSheet("color: gray; font-size: 9pt;")
        note.setWordWrap(True)
        uv.addWidget(note)
        self._upload_ch_checks: list[QtWidgets.QCheckBox] = []
        for i in range(CHANNELS):
            cb = QtWidgets.QCheckBox(f"CH{i}")
            cb.setChecked(True)
            self._upload_ch_checks.append(cb)
            uv.addWidget(cb)
        form.addRow(upload_group)
        return w

    def _build_gain_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        vbox = QtWidgets.QVBoxLayout(w)
        self._gain_spins:   list[QtWidgets.QDoubleSpinBox] = []
        self._offset_spins: list[QtWidgets.QSpinBox]       = []
        for i in range(CHANNELS):
            grp  = QtWidgets.QGroupBox(f"CH{i}")
            form = QtWidgets.QFormLayout(grp)
            gs = QtWidgets.QDoubleSpinBox()
            gs.setRange(0.001, 2.0)
            gs.setDecimals(3)
            gs.setValue(1.0)
            gs.setSingleStep(0.1)
            os_ = QtWidgets.QSpinBox()
            os_.setRange(-32768, 32767)
            form.addRow("Gain",   gs)
            form.addRow("Offset", os_)
            self._gain_spins.append(gs)
            self._offset_spins.append(os_)
            vbox.addWidget(grp)
        self._gain_status = QtWidgets.QLabel("")
        apply_btn = QtWidgets.QPushButton("Apply Gain/Offset")
        apply_btn.clicked.connect(self._apply_gain)
        vbox.addWidget(apply_btn)
        vbox.addWidget(self._gain_status)
        vbox.addStretch()
        return w

    def _build_trigger_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(w)
        self._trig_config = QtWidgets.QLineEdit("0x00000001")
        form.addRow("Config word (hex)", self._trig_config)
        self._trig_delay_spins: list[QtWidgets.QSpinBox] = []
        for i in range(CHANNELS):
            sp = QtWidgets.QSpinBox()
            sp.setRange(0, 0x7FFFFFFF)
            self._trig_delay_spins.append(sp)
            form.addRow(f"CH{i} delay", sp)
        self._trig_status = QtWidgets.QLabel("")
        apply_btn = QtWidgets.QPushButton("Apply Trigger")
        apply_btn.clicked.connect(self._apply_trigger)
        form.addRow(apply_btn)
        form.addRow(self._trig_status)
        return w

    def _build_capture_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(w)
        self._cap_ch_combo = QtWidgets.QComboBox()
        for i in range(CHANNELS):
            self._cap_ch_combo.addItem(f"CH{i}")
        self._cap_n_spin = QtWidgets.QSpinBox()
        self._cap_n_spin.setRange(1, 16384)
        self._cap_n_spin.setValue(4096)
        self._cap_status = QtWidgets.QLabel("")
        form.addRow("Channel",  self._cap_ch_combo)
        form.addRow("N samples", self._cap_n_spin)
        cap_btn   = QtWidgets.QPushButton("Capture")
        clear_btn = QtWidgets.QPushButton("Clear Overlay")
        cap_btn.clicked.connect(self._do_capture)
        clear_btn.clicked.connect(self._clear_capture_overlay)
        form.addRow(cap_btn)
        form.addRow(clear_btn)
        form.addRow(self._cap_status)
        return w

    def _build_slots_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(w)
        self._slot_spin  = QtWidgets.QSpinBox()
        self._slot_spin.setRange(0, 7)
        self._slot_fname = QtWidgets.QLineEdit("waveform.bin")
        form.addRow("Slot",              self._slot_spin)
        form.addRow("Filename on board", self._slot_fname)

        btn_row = QtWidgets.QHBoxLayout()
        preload_btn = QtWidgets.QPushButton("Preload")
        play_btn    = QtWidgets.QPushButton("Play")
        delete_btn  = QtWidgets.QPushButton("Delete")
        preload_btn.clicked.connect(self._slot_preload)
        play_btn.clicked.connect(self._slot_play)
        delete_btn.clicked.connect(self._slot_delete)
        btn_row.addWidget(preload_btn)
        btn_row.addWidget(play_btn)
        btn_row.addWidget(delete_btn)
        btn_widget = QtWidgets.QWidget()
        btn_widget.setLayout(btn_row)
        form.addRow(btn_widget)

        self._slot_seq_edit = QtWidgets.QLineEdit()
        self._slot_seq_edit.setPlaceholderText("e.g. 0,1,2")
        form.addRow("Sequence (slot IDs)", self._slot_seq_edit)
        seq_btn = QtWidgets.QPushButton("Play Sequence")
        seq_btn.clicked.connect(self._slot_sequence)
        self._slot_status = QtWidgets.QLabel("")
        form.addRow(seq_btn)
        form.addRow(self._slot_status)
        return w

    def _build_compiler_tab(self) -> QtWidgets.QWidget:
        w = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(w)
        self._comp_max_err = QtWidgets.QDoubleSpinBox()
        self._comp_max_err.setRange(0.01, 100.0)
        self._comp_max_err.setDecimals(2)
        self._comp_max_err.setValue(0.5)
        self._comp_max_err.setSuffix(" LSB")
        form.addRow("Max error", self._comp_max_err)
        self._comp_stats_label = QtWidgets.QLabel("No upload yet.")
        self._comp_stats_label.setWordWrap(True)
        form.addRow("Stats", self._comp_stats_label)
        return w

    # ------------------------------------------------------------------
    def _connect_signals(self):
        self._ch_combo.currentIndexChanged.connect(self._on_ch_changed)
        self._mode_combo.currentIndexChanged.connect(self._on_mode_changed)
        self._draw_combo.currentIndexChanged.connect(self._on_draw_changed)
        self._canvas.pointDrawn.connect(self._model.set_point)
        self._canvas.lineDrawn.connect(
            lambda ch, s, sv, e, ev: self._model.draw_line(ch, s, e, sv, ev)
        )
        self._canvas.cursorMoved.connect(
            lambda idx, t, v: self._cursor_label.setText(
                f"idx={idx}  t={t:.2f} ns  V={v:.4f} V"
            )
        )
        self._model.changed.connect(self._refresh_canvas)

    # ------------------------------------------------------------------
    def _refresh_canvas(self):
        self._canvas.set_data(self._model.samples.copy(), SAMPLE_RATE_HZ)
        self._update_duration_label()

    def _update_duration_label(self):
        secs = self._model.num_samples / SAMPLE_RATE_HZ
        if secs >= 1e-3:
            self._duration_label.setText(f"{secs*1e3:.3f} ms")
        elif secs >= 1e-6:
            self._duration_label.setText(f"{secs*1e6:.2f} µs")
        else:
            self._duration_label.setText(f"{secs*1e9:.1f} ns")

    # ------------------------------------------------------------------
    # Toolbar actions
    # ------------------------------------------------------------------
    def _new(self):
        if not self._confirm_discard():
            return
        self._model.clear(0.0)
        self._name_edit.setText("untitled_waveform")
        self._samples_spin.setValue(DEFAULT_SAMPLES)

    def _load_csv(self):
        if not self._confirm_discard():
            return
        path, _ = QtWidgets.QFileDialog.getOpenFileName(
            self, "Load CSV", "", "CSV files (*.csv);;All files (*.*)"
        )
        if not path:
            return
        try:
            waveform = load_csv(path)
            self._model.load_waveform(waveform)
            self._name_edit.setText(waveform.name)
            self._samples_spin.blockSignals(True)
            n = int(np.clip(waveform.num_samples, MIN_SAMPLES, MAX_SAMPLES))
            self._samples_spin.setValue(n)
            self._samples_spin.blockSignals(False)
        except Exception as exc:
            QtWidgets.QMessageBox.critical(self, "Load error", str(exc))

    def _save_csv(self):
        path, _ = QtWidgets.QFileDialog.getSaveFileName(
            self, "Save CSV", f"{self._model.name}.csv",
            "CSV files (*.csv);;All files (*.*)"
        )
        if not path:
            return
        try:
            wf = self._model.to_waveform()
            save_csv(path, wf, as_dac_codes=True)
        except Exception as exc:
            QtWidgets.QMessageBox.critical(self, "Save error", str(exc))

    def _generate(self):
        dlg = WaveformGeneratorDialog(
            self,
            channels=CHANNELS,
            default_name=self._model.name,
            sample_count=self._model.num_samples,
        )
        if dlg.exec() != QtWidgets.QDialog.Accepted or dlg.result_data is None:
            return
        data = dlg.result_data
        self._samples_spin.blockSignals(True)
        self._samples_spin.setValue(data.shape[-1])
        self._samples_spin.blockSignals(False)
        self._model.set_sample_count(data.shape[-1])
        self._model.set_all_samples(data)
        self._name_edit.setText(dlg.result_name)

    def _clear_channel(self):
        self._model.clear_channel(self._active_channel, self._clear_val.value())

    def _clear_all(self):
        self._model.clear(self._clear_val.value())

    # ------------------------------------------------------------------
    # Channel / mode controls
    # ------------------------------------------------------------------
    def _on_ch_changed(self, idx: int):
        self._active_channel = idx
        self._canvas.set_active_channel(idx)

    def _on_mode_changed(self, idx: int):
        mode = "navigate" if idx == 0 else "edit"
        self._canvas.set_interaction_mode(mode)
        self._draw_combo.setEnabled(idx == 1)

    def _on_draw_changed(self, idx: int):
        self._canvas.set_edit_mode("point" if idx == 0 else "line")

    # ------------------------------------------------------------------
    # Board connection
    # ------------------------------------------------------------------
    def _connect_board(self):
        if not _AWG_AVAILABLE:
            QtWidgets.QMessageBox.warning(
                self, "ufisna_awg not found",
                "Cannot import ufisna_awg — check that the software/ directory is on sys.path."
            )
            return

        host = self._client.host if self._client else "192.168.2.50"
        port = self._client.port if self._client else 33285
        dlg = BoardConnectDialog(host, port, parent=self)
        if dlg.exec() != QtWidgets.QDialog.Accepted:
            return

        try:
            QtWidgets.QApplication.setOverrideCursor(QtCore.Qt.WaitCursor)
            client = AWGClient(dlg.host, dlg.port, dlg.timeout)
            client.connect()
            status = client.get_status()
            QtWidgets.QApplication.restoreOverrideCursor()
        except Exception as exc:
            QtWidgets.QApplication.restoreOverrideCursor()
            QtWidgets.QMessageBox.warning(
                self, "Connection failed",
                f"Could not reach {dlg.host}:{dlg.port}\n\n{exc}"
            )
            return

        if self._client is not None:
            try:
                self._client.disconnect()
            except Exception:
                pass
        self._client = client
        self._set_board_actions_enabled(True)
        self._update_status_bar(status)
        self._poll_timer.start(2000)

    def _set_board_actions_enabled(self, enabled: bool):
        for act in (self._upload_act, self._start_act, self._stop_act,
                    self._swap_act, self._flush_act):
            act.setEnabled(enabled)
        if not enabled:
            self._conn_label.setText("Not connected")
            self._conn_label.setStyleSheet("color: gray;")
            self._magic_label.setText("MAGIC ✗")
            self._magic_label.setStyleSheet("color: gray;")
            self._core1_label.setText("core1 ✗")
            self._core1_label.setStyleSheet("color: gray;")
            self._running_label.setText("○ stopped")
            self._running_label.setStyleSheet("color: gray;")

    def _poll_status(self):
        if self._client is None:
            self._poll_timer.stop()
            return
        try:
            status = self._client.get_status()
            self._update_status_bar(status)
        except Exception:
            self._poll_timer.stop()
            try:
                self._client.disconnect()
            except Exception:
                pass
            self._client = None
            self._set_board_actions_enabled(False)

    def _update_status_bar(self, status: dict):
        host = self._client.host if self._client else "?"
        port = self._client.port if self._client else 0
        self._conn_label.setText(f"{host}:{port}")
        self._conn_label.setStyleSheet("color: green;")

        magic_ok = status.get("pl_magic") == _MAGIC_EXPECTED
        self._magic_label.setText("MAGIC ✓" if magic_ok else "MAGIC ✗")
        self._magic_label.setStyleSheet("color: green;" if magic_ok else "color: red;")

        core1_ok = bool(status.get("core1_ready"))
        self._core1_label.setText("core1 ✓" if core1_ok else "core1 ✗")
        self._core1_label.setStyleSheet("color: green;" if core1_ok else "color: orange;")

        running = bool(status.get("running"))
        self._running_label.setText("● RUNNING" if running else "○ stopped")
        self._running_label.setStyleSheet(
            "color: green; font-weight: bold;" if running else "color: gray;"
        )
        self._stats_label.setText(
            f"↑{status.get('upload_count', 0)}  ✗{status.get('error_count', 0)}"
        )

    # ------------------------------------------------------------------
    # Board actions
    # ------------------------------------------------------------------
    def _upload(self):
        if self._client is None:
            return
        out_channels = [i for i, cb in enumerate(self._upload_ch_checks) if cb.isChecked()]
        if not out_channels:
            QtWidgets.QMessageBox.warning(self, "Upload", "No output channels selected.")
            return
        try:
            QtWidgets.QApplication.setOverrideCursor(QtCore.Qt.WaitCursor)
            codes = voltage_to_code(self._model.samples)   # (CHANNELS, N) int array
            # UFIS has one waveform buffer — compile the active channel's waveform once
            # and route it to all selected hardware outputs via the channel mask.
            src = codes[self._active_channel]
            max_err = self._comp_max_err.value()
            stats = self._client.upload(src, channels=out_channels, max_error=max_err)
            QtWidgets.QApplication.restoreOverrideCursor()
            self._show_compiler_stats(stats)
            self._tabs.setCurrentIndex(6)   # jump to Compiler tab
        except Exception as exc:
            QtWidgets.QApplication.restoreOverrideCursor()
            QtWidgets.QMessageBox.critical(self, "Upload error", str(exc))

    def _show_compiler_stats(self, stats) -> None:
        try:
            lines = [
                f"Segments:   {stats.segments}",
                f"Ratio:      {stats.compression_ratio:.2f}×",
                f"Max error:  {stats.max_error_lsb:.3f} LSB",
                f"HOLD:       {stats.hold_count}",
                f"RAMP:       {stats.ramp_count}",
                f"SPLINE:     {stats.spline_count}",
                f"QUINTIC:    {stats.quintic_count}",
                f"SINE:       {stats.sine_count}",
                f"CHIRP:      {stats.chirp_count}",
            ]
            self._comp_stats_label.setText("\n".join(lines))
        except AttributeError:
            self._comp_stats_label.setText(str(stats))

    def _board_start(self):
        if self._client is None:
            return
        try:
            status = self._client.start()
            self._update_status_bar(status)
        except Exception as exc:
            QtWidgets.QMessageBox.critical(self, "Start error", str(exc))

    def _board_stop(self):
        if self._client is None:
            return
        try:
            status = self._client.stop()
            self._update_status_bar(status)
        except Exception as exc:
            QtWidgets.QMessageBox.critical(self, "Stop error", str(exc))

    def _board_swap(self):
        if self._client is None:
            return
        try:
            status = self._client.swap()
            self._update_status_bar(status)
        except Exception as exc:
            QtWidgets.QMessageBox.critical(self, "Swap error", str(exc))

    def _board_flush(self):
        if self._client is None:
            return
        try:
            status = self._client.fifo_flush()
            self._update_status_bar(status)
        except Exception as exc:
            QtWidgets.QMessageBox.critical(self, "Flush error", str(exc))

    # ------------------------------------------------------------------
    # Gain / Trigger
    # ------------------------------------------------------------------
    def _apply_gain(self):
        if self._client is None:
            self._gain_status.setText("Not connected")
            self._gain_status.setStyleSheet("color: red;")
            return
        try:
            for i in range(CHANNELS):
                self._client.set_gain(
                    i, self._gain_spins[i].value(), self._offset_spins[i].value()
                )
            self._gain_status.setText("OK")
            self._gain_status.setStyleSheet("color: green;")
        except Exception as exc:
            self._gain_status.setText(f"Error: {exc}")
            self._gain_status.setStyleSheet("color: red;")

    def _apply_trigger(self):
        if self._client is None:
            self._trig_status.setText("Not connected")
            self._trig_status.setStyleSheet("color: red;")
            return
        try:
            cfg_text = self._trig_config.text().strip()
            config = int(cfg_text, 16) if cfg_text.lower().startswith("0x") else int(cfg_text)
            delays = tuple(sp.value() for sp in self._trig_delay_spins)
            self._client.set_trigger(config, delays)
            self._trig_status.setText("OK")
            self._trig_status.setStyleSheet("color: green;")
        except Exception as exc:
            self._trig_status.setText(f"Error: {exc}")
            self._trig_status.setStyleSheet("color: red;")

    # ------------------------------------------------------------------
    # Capture
    # ------------------------------------------------------------------
    def _do_capture(self):
        if self._client is None:
            self._cap_status.setText("Not connected")
            self._cap_status.setStyleSheet("color: red;")
            return
        ch = self._cap_ch_combo.currentIndex()
        n  = self._cap_n_spin.value()
        try:
            QtWidgets.QApplication.setOverrideCursor(QtCore.Qt.WaitCursor)
            raw   = self._client.capture(ch, n)
            QtWidgets.QApplication.restoreOverrideCursor()
            volts = code_to_voltage(raw.astype(np.float64))
            self._clear_capture_overlay()
            item = pg.PlotDataItem(
                x=np.arange(len(volts)),
                y=volts,
                pen=pg.mkPen(CHANNEL_COLORS[ch], style=QtCore.Qt.DashLine, width=2),
            )
            self._canvas.getPlotItem().addItem(item)
            self._capture_items.append(item)
            self._cap_status.setText(f"Captured {n} samples from CH{ch}")
            self._cap_status.setStyleSheet("color: green;")
        except Exception as exc:
            QtWidgets.QApplication.restoreOverrideCursor()
            self._cap_status.setText(f"Error: {exc}")
            self._cap_status.setStyleSheet("color: red;")

    def _clear_capture_overlay(self):
        for item in self._capture_items:
            try:
                self._canvas.getPlotItem().removeItem(item)
            except Exception:
                pass
        self._capture_items.clear()

    # ------------------------------------------------------------------
    # Slots
    # ------------------------------------------------------------------
    def _slot_preload(self):
        if self._client is None:
            self._slot_status.setText("Not connected")
            self._slot_status.setStyleSheet("color: red;")
            return
        try:
            status = self._client.preload(self._slot_fname.text(), self._slot_spin.value())
            self._update_status_bar(status)
            self._slot_status.setText("Preloaded OK")
            self._slot_status.setStyleSheet("color: green;")
        except Exception as exc:
            self._slot_status.setText(f"Error: {exc}")
            self._slot_status.setStyleSheet("color: red;")

    def _slot_play(self):
        if self._client is None:
            self._slot_status.setText("Not connected")
            self._slot_status.setStyleSheet("color: red;")
            return
        try:
            status = self._client.play_slot(self._slot_spin.value())
            self._update_status_bar(status)
            self._slot_status.setText("Playing OK")
            self._slot_status.setStyleSheet("color: green;")
        except Exception as exc:
            self._slot_status.setText(f"Error: {exc}")
            self._slot_status.setStyleSheet("color: red;")

    def _slot_delete(self):
        if self._client is None:
            self._slot_status.setText("Not connected")
            self._slot_status.setStyleSheet("color: red;")
            return
        try:
            status = self._client.delete_slot(self._slot_spin.value())
            self._update_status_bar(status)
            self._slot_status.setText("Deleted OK")
            self._slot_status.setStyleSheet("color: green;")
        except Exception as exc:
            self._slot_status.setText(f"Error: {exc}")
            self._slot_status.setStyleSheet("color: red;")

    def _slot_sequence(self):
        if self._client is None:
            self._slot_status.setText("Not connected")
            self._slot_status.setStyleSheet("color: red;")
            return
        try:
            raw = self._slot_seq_edit.text().strip()
            slots = [int(x.strip()) for x in raw.split(",") if x.strip()]
            if not slots:
                self._slot_status.setText("No slots specified")
                return
            self._client.sequence(slots)
            self._slot_status.setText(f"Sequence {slots} sent")
            self._slot_status.setStyleSheet("color: green;")
        except Exception as exc:
            self._slot_status.setText(f"Error: {exc}")
            self._slot_status.setStyleSheet("color: red;")

    # ------------------------------------------------------------------
    def _confirm_discard(self) -> bool:
        resp = QtWidgets.QMessageBox.question(
            self, "Discard changes?", "Discard current waveform?",
            QtWidgets.QMessageBox.Yes | QtWidgets.QMessageBox.Cancel,
        )
        return resp == QtWidgets.QMessageBox.Yes

    def closeEvent(self, event):
        self._poll_timer.stop()
        if self._client is not None:
            try:
                self._client.disconnect()
            except Exception:
                pass
        super().closeEvent(event)

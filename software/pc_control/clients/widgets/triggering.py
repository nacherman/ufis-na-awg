"""Trigger control widget."""

from __future__ import annotations

from typing import Optional

from PySide6.QtCore import Qt
from PySide6.QtWidgets import (
    QGridLayout,
    QGroupBox,
    QLabel,
    QPlainTextEdit,
    QPushButton,
    QSpinBox,
    QVBoxLayout,
    QWidget,
)

from ..services.state import ApplicationState
from ..services.api_client import DeathApiClient
from ..utils.async_tasks import TaskSignals, run_in_thread


class TriggerWidget(QWidget):
    """Panel exposing branch/trigger operations."""

    def __init__(self, state: ApplicationState, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._state = state
        self._client: Optional[DeathApiClient] = None
        self._tasks: list[TaskSignals] = []

        layout = QVBoxLayout(self)

        controls = QGroupBox("Trigger Controls")
        grid = QGridLayout(controls)

        self._sequence_spin = QSpinBox()
        self._sequence_spin.setRange(0, 255)
        self._trigger_count_spin = QSpinBox()
        self._trigger_count_spin.setRange(1, 256)
        self._trigger_count_spin.setValue(1)

        self._branch_btn = QPushButton("Branch")
        self._trigger_btn = QPushButton("Trigger")
        self._branch_trigger_btn = QPushButton("Branch + Trigger")
        self._multi_trigger_btn = QPushButton("Trigger N Times")
        self._simulate_btn = QPushButton("Simulate N Triggers")
        self._reset_btn = QPushButton("Reset Branch Checksum")

        grid.addWidget(QLabel("Sequence Index"), 0, 0)
        grid.addWidget(self._sequence_spin, 0, 1)
        grid.addWidget(QLabel("Count"), 1, 0)
        grid.addWidget(self._trigger_count_spin, 1, 1)
        grid.addWidget(self._branch_btn, 2, 0)
        grid.addWidget(self._trigger_btn, 2, 1)
        grid.addWidget(self._branch_trigger_btn, 3, 0, 1, 2)
        grid.addWidget(self._multi_trigger_btn, 4, 0, 1, 2)
        grid.addWidget(self._simulate_btn, 5, 0, 1, 2)
        grid.addWidget(self._reset_btn, 6, 0, 1, 2)

        layout.addWidget(controls)

        self._log = QPlainTextEdit()
        self._log.setReadOnly(True)
        layout.addWidget(self._log, stretch=1)

        self._branch_btn.clicked.connect(self._branch)
        self._trigger_btn.clicked.connect(self._trigger)
        self._branch_trigger_btn.clicked.connect(self._branch_and_trigger)
        self._multi_trigger_btn.clicked.connect(self._multi_trigger)
        self._simulate_btn.clicked.connect(self._simulate_triggers)
        self._reset_btn.clicked.connect(self._reset_checksum)

    def _ensure_client(self) -> bool:
        if self._state.api_client is None:
            self._log.appendPlainText("[WARN] Connect to a board first.")
            return False
        self._client = self._state.api_client
        return True

    def _track_task(self, task: TaskSignals) -> None:
        self._tasks.append(task)

        def _cleanup(_):
            try:
                self._tasks.remove(task)
            except ValueError:
                pass

        task.finished.connect(_cleanup)
        task.error.connect(_cleanup)

    def _branch(self) -> None:
        if not self._ensure_client():
            return
        index = self._sequence_spin.value()

        task = run_in_thread(self._client.branch_to, index)
        self._track_task(task)
        task.finished.connect(lambda _: self._log.appendPlainText(f"Branched to {index}"))
        task.error.connect(lambda exc: self._log.appendPlainText(f"[ERROR] {exc}"))

    def _trigger(self) -> None:
        if not self._ensure_client():
            return
        task = run_in_thread(self._client.trigger)
        self._track_task(task)
        task.finished.connect(lambda _: self._log.appendPlainText("Trigger sent"))
        task.error.connect(lambda exc: self._log.appendPlainText(f"[ERROR] {exc}"))

    def _branch_and_trigger(self) -> None:
        self._branch()
        self._trigger()

    def _multi_trigger(self) -> None:
        if not self._ensure_client():
            return
        count = self._trigger_count_spin.value()

        def _run():
            for _ in range(count):
                self._client.trigger()
            return True

        task = run_in_thread(_run)
        self._track_task(task)
        task.finished.connect(lambda _: self._log.appendPlainText(f"Sent {count} triggers"))
        task.error.connect(lambda exc: self._log.appendPlainText(f"[ERROR] {exc}"))

    def _simulate_triggers(self) -> None:
        if not self._ensure_client():
            return
        count = self._trigger_count_spin.value()

        task = run_in_thread(self._client.simulate_triggers, count)
        self._track_task(task)
        task.finished.connect(lambda _: self._log.appendPlainText(f"Simulated {count} triggers"))
        task.error.connect(lambda exc: self._log.appendPlainText(f"[ERROR] {exc}"))

    def _reset_checksum(self) -> None:
        if not self._ensure_client():
            return
        task = run_in_thread(self._client.reset_branch_checksum)
        self._track_task(task)
        task.finished.connect(lambda _: self._log.appendPlainText("Branch checksum reset"))
        task.error.connect(lambda exc: self._log.appendPlainText(f"[ERROR] {exc}"))



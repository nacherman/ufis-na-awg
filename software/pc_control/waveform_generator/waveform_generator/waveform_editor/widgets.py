from __future__ import annotations

from typing import List, Optional, Tuple

import numpy as np
from PySide6 import QtCore, QtGui, QtWidgets
import pyqtgraph as pg

from .constants import CHANNELS, DEFAULT_SAMPLES, OUTPUT_MAX_V, OUTPUT_MIN_V, SAMPLE_RATE_HZ


class WaveformCanvas(pg.PlotWidget):
    pointDrawn = QtCore.Signal(int, int, float)  # channel, index, value
    lineDrawn = QtCore.Signal(int, int, float, int, float)  # channel, start_idx, start_val, end_idx, end_val
    cursorMoved = QtCore.Signal(int, float, float)  # index, time_ns, voltage
    selectionChanged = QtCore.Signal(int, int)  # start, end
    selectionCleared = QtCore.Signal()
    selectionDragStarted = QtCore.Signal(int, int)  # start, end
    selectionDragUpdated = QtCore.Signal(int, float)  # delta_index, delta_voltage
    selectionDragFinished = QtCore.Signal(int, float)  # delta_index, delta_voltage

    def __init__(self, parent: Optional[QtWidgets.QWidget] = None):
        super().__init__(parent=parent, background="w")

        self._data = np.zeros((CHANNELS, DEFAULT_SAMPLES), dtype=float)
        self._sample_rate = SAMPLE_RATE_HZ
        self._plot_items: List[pg.PlotDataItem] = []
        self._display_mode = "line"
        self._edit_mode = "point"
        self._interaction_mode = "navigate"
        self._active_channel = 0
        self._channel_visibility = [True] * CHANNELS
        self._dragging = False
        self._line_anchor: Optional[tuple[int, float]] = None
        
        # Simple rectangular selection
        self._selection_rect: Optional[dict] = None  # {"x1": int, "y1": float, "x2": int, "y2": float}
        self._selection_item: Optional[pg.RectROI] = None
        self._selection_start: Optional[tuple[int, float]] = None
        self._selection_dragging = False
        self._selection_move_active = False
        self._selection_move_anchor: Optional[tuple[int, float]] = None

        self.showGrid(x=True, y=True, alpha=0.3)
        self.getPlotItem().setMenuEnabled(False)
        self.getPlotItem().showAxis("top", show=True)
        self.getPlotItem().setLabel("left", "Voltage (V)")
        self.getPlotItem().setLabel("bottom", "Sample Index")
        self._time_axis = self.getPlotItem().getAxis("top")
        self._time_axis.setLabel("Time (ns)")

        self.scene().sigMouseMoved.connect(self._handle_mouse_move)

    # ------------------------------------------------------------------
    # Configuration
    # ------------------------------------------------------------------
    def set_data(self, samples: np.ndarray, sample_rate: float):
        self._data = samples
        self._sample_rate = sample_rate
        if len(self._channel_visibility) != self._data.shape[0]:
            self._channel_visibility = [True] * self._data.shape[0]
        self._ensure_plot_items()
        self._rebuild_plot()
        if self._selection_rect:
            max_idx = samples.shape[1] - 1
            if self._selection_rect["x2"] > max_idx:
                self.clear_selection()
            else:
                self._update_selection_item()

    def set_display_mode(self, mode: str):
        if mode not in ("line", "points"):
            return
        if mode != self._display_mode:
            self._display_mode = mode
            self._rebuild_plot()

    def set_edit_mode(self, mode: str):
        if mode in ("point", "line", "select"):
            self._edit_mode = mode

    def set_interaction_mode(self, mode: str):
        if mode not in ("navigate", "edit"):
            return
        self._interaction_mode = mode
        vb = self.getViewBox()
        vb.setMouseEnabled(mode == "navigate", mode == "navigate")

    def set_active_channel(self, channel: int):
        if 0 <= channel < self._data.shape[0]:
            self._active_channel = channel

    def set_channel_visible(self, channel: int, visible: bool):
        if 0 <= channel < len(self._channel_visibility):
            self._channel_visibility[channel] = bool(visible)
            self._rebuild_plot()

    def active_channel(self) -> int:
        return self._active_channel

    # ------------------------------------------------------------------
    def _colors(self) -> List[QtGui.QColor]:
        return [
            QtGui.QColor("#1f77b4"),
            QtGui.QColor("#ff7f0e"),
            QtGui.QColor("#2ca02c"),
            QtGui.QColor("#d62728"),
        ]

    def _ensure_plot_items(self):
        needed = self._data.shape[0]
        plot = self.getPlotItem()
        while len(self._plot_items) < needed:
            item = pg.PlotDataItem()
            plot.addItem(item)
            self._plot_items.append(item)
        while len(self._plot_items) > needed:
            item = self._plot_items.pop()
            plot.removeItem(item)

    def _rebuild_plot(self):
        self._ensure_plot_items()
        x = np.arange(self._data.shape[1])
        colors = self._colors()
        for ch, item in enumerate(self._plot_items):
            visible = ch < len(self._channel_visibility) and self._channel_visibility[ch]
            item.setVisible(visible)
            if not visible:
                continue
            color = colors[ch % len(colors)]
            y = self._data[ch]
            item.setData(x=x, y=y)
            if self._display_mode == "points":
                item.setPen(pg.mkPen(color, width=0.5))
                item.setSymbol("o")
                item.setSymbolSize(5)
                item.setSymbolBrush(pg.mkBrush(color))
                item.setSymbolPen(pg.mkPen(color))
            else:
                item.setSymbol(None)
                item.setPen(pg.mkPen(color, width=1.5 if ch == self._active_channel else 1.0))

        self._update_selection_item()

    def _update_selection_item(self):
        if self._selection_rect and self._data.size:
            if self._selection_item is None:
                self._selection_item = pg.RectROI([0, 0], [1, 1], pen=pg.mkPen('b', width=2))
                self._selection_item.setZValue(10)
                self.getPlotItem().addItem(self._selection_item)
            
            x1, y1 = self._selection_rect["x1"], self._selection_rect["y1"]
            x2, y2 = self._selection_rect["x2"], self._selection_rect["y2"]
            self._selection_item.setPos([min(x1, x2), min(y1, y2)])
            self._selection_item.setSize([abs(x2 - x1), abs(y2 - y1)])
        elif self._selection_item:
            self.getPlotItem().removeItem(self._selection_item)
            self._selection_item = None

    def clear_selection(self):
        self._selection_rect = None
        self._selection_start = None
        self._selection_dragging = False
        self._selection_move_active = False
        self._update_selection_item()
        self.selectionCleared.emit()

    def set_selection_rect(self, x1: int, y1: float, x2: int, y2: float):
        x1 = max(0, min(int(x1), self._data.shape[1] - 1))
        x2 = max(0, min(int(x2), self._data.shape[1] - 1))
        y1 = float(np.clip(y1, OUTPUT_MIN_V, OUTPUT_MAX_V))
        y2 = float(np.clip(y2, OUTPUT_MIN_V, OUTPUT_MAX_V))
        
        self._selection_rect = {"x1": x1, "y1": y1, "x2": x2, "y2": y2}
        self._update_selection_item()
        self.selectionChanged.emit(min(x1, x2), max(x1, x2))

    def selection_range(self) -> Optional[Tuple[int, int]]:
        if not self._selection_rect:
            return None
        x1, x2 = self._selection_rect["x1"], self._selection_rect["x2"]
        return min(x1, x2), max(x1, x2)

    def get_selected_indices(self) -> np.ndarray:
        """Get indices of samples that fall within the selection rectangle"""
        if not self._selection_rect:
            return np.array([], dtype=int)
        
        x1, y1 = self._selection_rect["x1"], self._selection_rect["y1"]
        x2, y2 = self._selection_rect["x2"], self._selection_rect["y2"]
        
        # Get bounds
        x_min, x_max = min(x1, x2), max(x1, x2)
        y_min, y_max = min(y1, y2), max(y1, y2)
        
        # Find samples in rectangle
        channel_data = self._data[self._active_channel]
        indices = []
        for i in range(x_min, min(x_max + 1, len(channel_data))):
            if y_min <= channel_data[i] <= y_max:
                indices.append(i)
        
        return np.array(indices, dtype=int)

    # ------------------------------------------------------------------
    # Interaction handlers
    # ------------------------------------------------------------------
    def _map_pos_to_waveform(self, event_pos: QtCore.QPointF) -> Optional[tuple[int, float]]:
        vb = self.getPlotItem().vb
        view_pos = vb.mapSceneToView(event_pos)
        index = int(round(view_pos.x()))
        if index < 0 or index >= self._data.shape[1]:
            return None
        voltage = float(np.clip(view_pos.y(), OUTPUT_MIN_V, OUTPUT_MAX_V))
        return index, voltage

    def mousePressEvent(self, event: QtGui.QMouseEvent):
        if self._edit_mode == "select" and event.button() == QtCore.Qt.RightButton:
            self.clear_selection()
            event.accept()
            return
            
        if self._interaction_mode == "navigate" or event.button() != QtCore.Qt.LeftButton:
            return super().mousePressEvent(event)
            
        mapped = self._map_pos_to_waveform(event.position())
        if not mapped:
            return
            
        index, value = mapped
        
        if self._edit_mode == "point":
            self.pointDrawn.emit(self._active_channel, index, value)
            self._dragging = True
        elif self._edit_mode == "line":
            self._line_anchor = (index, value)
        elif self._edit_mode == "select":
            # Check if clicking inside existing selection to move it
            if self._selection_rect:
                x1, y1 = self._selection_rect["x1"], self._selection_rect["y1"]
                x2, y2 = self._selection_rect["x2"], self._selection_rect["y2"]
                x_min, x_max = min(x1, x2), max(x1, x2)
                y_min, y_max = min(y1, y2), max(y1, y2)
                
                if x_min <= index <= x_max and y_min <= value <= y_max:
                    # Start moving selection
                    self._selection_move_active = True
                    self._selection_move_anchor = (index, value)
                    self.selectionDragStarted.emit(x_min, x_max)
                    event.accept()
                    return
            
            # Start new selection
            self._selection_start = (index, value)
            self._selection_dragging = True
            self.set_selection_rect(index, value, index, value)
            
        event.accept()

    def mouseMoveEvent(self, event: QtGui.QMouseEvent):
        if self._interaction_mode == "navigate":
            return super().mouseMoveEvent(event)
            
        if self._dragging and self._edit_mode == "point" and (event.buttons() & QtCore.Qt.LeftButton):
            mapped = self._map_pos_to_waveform(event.position())
            if mapped:
                index, value = mapped
                self.pointDrawn.emit(self._active_channel, index, value)
            event.accept()
            return
            
        if self._edit_mode == "select":
            mapped = self._map_pos_to_waveform(event.position())
            if not mapped:
                return
                
            index, value = mapped
            
            if self._selection_dragging and self._selection_start:
                # Update selection rectangle
                start_x, start_y = self._selection_start
                self.set_selection_rect(start_x, start_y, index, value)
                event.accept()
                return
                
            if self._selection_move_active and self._selection_move_anchor:
                # Move selection
                anchor_x, anchor_y = self._selection_move_anchor
                delta_index = index - anchor_x
                delta_voltage = value - anchor_y
                self.selectionDragUpdated.emit(delta_index, delta_voltage)
                event.accept()
                return
                
        return super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event: QtGui.QMouseEvent):
        if self._interaction_mode == "navigate":
            return super().mouseReleaseEvent(event)
            
        if event.button() == QtCore.Qt.LeftButton:
            if self._edit_mode == "line" and self._line_anchor:
                mapped = self._map_pos_to_waveform(event.position())
                if mapped:
                    end_index, end_value = mapped
                    start_index, start_value = self._line_anchor
                    self.lineDrawn.emit(
                        self._active_channel,
                        start_index,
                        start_value,
                        end_index,
                        end_value,
                    )
                self._line_anchor = None
                
            self._dragging = False
            
            if self._edit_mode == "select":
                if self._selection_dragging:
                    self._selection_dragging = False
                    self._selection_start = None
                    
                if self._selection_move_active and self._selection_move_anchor:
                    mapped = self._map_pos_to_waveform(event.position())
                    if mapped:
                        index, value = mapped
                        anchor_x, anchor_y = self._selection_move_anchor
                        delta_index = index - anchor_x
                        delta_voltage = value - anchor_y
                        self.selectionDragFinished.emit(delta_index, delta_voltage)
                    
                    self._selection_move_active = False
                    self._selection_move_anchor = None
                    
            event.accept()
            return
            
        return super().mouseReleaseEvent(event)

    def _handle_mouse_move(self, pos: QtCore.QPointF):
        vb = self.getPlotItem().vb
        if not self.sceneBoundingRect().contains(pos):
            return
        view_pos = vb.mapSceneToView(pos)
        index = int(round(view_pos.x()))
        if not (0 <= index < self._data.shape[1]):
            return
        voltage = float(np.clip(view_pos.y(), OUTPUT_MIN_V, OUTPUT_MAX_V))
        time_ns = (index / self._sample_rate) * 1e9
        self.cursorMoved.emit(index, time_ns, voltage)

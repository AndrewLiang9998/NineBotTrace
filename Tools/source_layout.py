"""Read the split UI/engine source for static integration checks, in declared order."""
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
APP_SOURCE_FILES = (
    'NineBotTraceApp.swift', 'UnifiedCaptureEngine.swift',
    'UnifiedCaptureView.swift', 'ReturnKeyLab.swift', 'ReturnLabInputProbe.swift', 'MediaInputProbe.swift', 'GATTObservationProbe.swift', 'AdvancedDiagnostics.swift', 'CaptureLiveActivityCoordinator.swift',
    'CaptureStudioView.swift', 'ProjectionSurveyView.swift', 'BluetoothSurveyView.swift', 'BluetoothSurveyProbe.swift',
)
def app_source():
    return '\n'.join((ROOT / 'App' / name).read_text(encoding='utf-8') for name in APP_SOURCE_FILES)

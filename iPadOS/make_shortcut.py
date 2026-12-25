# Собирает файл команды «Переподключение» (подпись — shortcuts sign в build.sh).
# Действие — нативное App Intent приложения (ReconnectIntent), значок — синяя антенна.
# --auto: то же + условие «Когда iPad отключается от Wi‑Fi» → импорт сразу даёт автоматизацию.
import plistlib, sys, uuid

BUNDLE = "com.shiniru.hotspotkeeper.ipad"
out = sys.argv[1]
auto = "--auto" in sys.argv[2:]

wf = {
    "WFWorkflowClientVersion": "5206.0.6.502",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    # 463140863 — синий, 62068 — antenna.radiowaves.left.and.right
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 62068},
    "WFWorkflowImportQuestions": [],
    "WFWorkflowTypes": [],
    "WFWorkflowInputContentItemClasses": [],
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowHasShortcutInputVariables": False,
    "WFWorkflowHasOutputFallback": False,
    "WFQuickActionSurfaces": [],
    "WFWorkflowActions": [{
        "WFWorkflowActionIdentifier": BUNDLE + ".ReconnectIntent",
        "WFWorkflowActionParameters": {
            "AppIntentDescriptor": {
                "AppIntentIdentifier": "ReconnectIntent",
                "BundleIdentifier": BUNDLE,
                "Name": "HotspotKeeper",
                "TeamIdentifier": "None",
            },
            "UUID": str(uuid.uuid4()).upper(),
            "fromAutomation": auto,
        },
    }],
}
if auto:
    wf["WFWorkflowTriggers"] = [{
        "WFTriggerIdentifier": "WFWifiTrigger",
        "WFTriggerSerializedParameters": {"WFConnectionType": "disconnected"},
        "WFTriggerUUID": str(uuid.uuid4()).upper(),
    }]
plistlib.dump(wf, open(out, "wb"), fmt=plistlib.FMT_BINARY)

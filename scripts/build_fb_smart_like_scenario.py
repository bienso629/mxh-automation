#!/usr/bin/env python3
"""
Tạo gói kịch bản Smart-AutoClicker (v25) cho tác vụ Facebook Smart Like.
Đầu ra: assets/clicker_scenarios/fb_smart_like.zip
"""
import json
import os
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCENARIO_DIR = ROOT / "assets" / "clicker_scenarios"
TEMPLATE_PNG = SCENARIO_DIR / "fb_like_unliked_1080x1920.png"
OUTPUT_ZIP = SCENARIO_DIR / "fb_smart_like.zip"


def build_scenario_backup() -> dict:
    return {
        "version": 25,
        "screenWidth": 1080,
        "screenHeight": 1920,
        "scenario": {
            "scenario": {
                "id": 1,
                "name": "Facebook Smart Like",
                "detectionQuality": 1200,
                "computeRate": 0.0,
                "randomize": True,
                "keepScreenOn": True,
            },
            "events": [
                {
                    "event": {
                        "id": 10,
                        "scenarioId": 1,
                        "name": "Phat hien nut Like chua bam",
                        "conditionOperator": 1,
                        "priority": 0,
                        "enabledOnStart": True,
                        "type": "IMAGE_EVENT",
                        "keepDetecting": False,
                        "detectionCooldownMs": 1500,
                    },
                    "conditions": [
                        {
                            "id": 101,
                            "eventId": 10,
                            "name": "Nut Like Facebook chua bam",
                            "type": "ON_IMAGE_DETECTED",
                            "priority": 0,
                            "shouldBeDetected": True,
                            "path": "Condition_101.png",
                            "areaLeft": 103,
                            "areaTop": 1610,
                            "areaRight": 258,
                            "areaBottom": 1684,
                            "threshold": 12,
                            "detectionType": 3,
                            "detectionAreaLeft": 0,
                            "detectionAreaTop": 260,
                            "detectionAreaRight": 400,
                            "detectionAreaBottom": 1820,
                        }
                    ],
                    "actions": [
                        {
                            "action": {
                                "id": 1001,
                                "eventId": 10,
                                "priority": 0,
                                "name": "Bam vao nut Like",
                                "type": "CLICK",
                            },
                            "gestureFingers": [
                                {
                                    "finger": {
                                        "id": 2001,
                                        "actionId": 1001,
                                        "index": 0,
                                        "startTimeMs": 0,
                                    },
                                    "motions": [
                                        {
                                            "id": 3001,
                                            "fingerId": 2001,
                                            "index": 0,
                                            "motionType": "PRESS",
                                            "xCoordinateType": "CONDITION",
                                            "yCoordinateType": "CONDITION",
                                            "conditionId": 101,
                                            "xOffsetCoordinateType": "LITERAL",
                                            "yOffsetCoordinateType": "LITERAL",
                                            "xOffsetLiteral": 0,
                                            "yOffsetLiteral": 0,
                                        },
                                        {
                                            "id": 3002,
                                            "fingerId": 2001,
                                            "index": 1,
                                            "motionType": "WAIT",
                                            "durationMs": 60,
                                        },
                                        {
                                            "id": 3003,
                                            "fingerId": 2001,
                                            "index": 2,
                                            "motionType": "RELEASE",
                                        },
                                    ],
                                }
                            ],
                            "intentExtras": [],
                            "eventsToggle": [],
                        },
                        {
                            "action": {
                                "id": 1002,
                                "eventId": 10,
                                "priority": 1,
                                "name": "Nghi tu nhien sau khi Like",
                                "type": "PAUSE",
                                "pauseDuration": 1100,
                            },
                            "gestureFingers": [],
                            "intentExtras": [],
                            "eventsToggle": [],
                        },
                        {
                            "action": {
                                "id": 1003,
                                "eventId": 10,
                                "priority": 2,
                                "name": "Luot sang bai viet tiep theo",
                                "type": "GESTURE",
                            },
                            "gestureFingers": [
                                {
                                    "finger": {
                                        "id": 2002,
                                        "actionId": 1003,
                                        "index": 0,
                                        "startTimeMs": 0,
                                    },
                                    "motions": [
                                        {
                                            "id": 3004,
                                            "fingerId": 2002,
                                            "index": 0,
                                            "motionType": "PRESS",
                                            "xCoordinateType": "LITERAL",
                                            "yCoordinateType": "LITERAL",
                                            "xLiteral": 540,
                                            "yLiteral": 1480,
                                            "xOffsetCoordinateType": "LITERAL",
                                            "yOffsetCoordinateType": "LITERAL",
                                            "xOffsetLiteral": 0,
                                            "yOffsetLiteral": 0,
                                        },
                                        {
                                            "id": 3005,
                                            "fingerId": 2002,
                                            "index": 1,
                                            "motionType": "MOVE",
                                            "durationMs": 360,
                                            "xCoordinateType": "LITERAL",
                                            "yCoordinateType": "LITERAL",
                                            "xLiteral": 540,
                                            "yLiteral": 520,
                                            "xOffsetCoordinateType": "LITERAL",
                                            "yOffsetCoordinateType": "LITERAL",
                                            "xOffsetLiteral": 0,
                                            "yOffsetLiteral": 0,
                                        },
                                        {
                                            "id": 3006,
                                            "fingerId": 2002,
                                            "index": 2,
                                            "motionType": "RELEASE",
                                        },
                                    ],
                                }
                            ],
                            "intentExtras": [],
                            "eventsToggle": [],
                        },
                        {
                            "action": {
                                "id": 1004,
                                "eventId": 10,
                                "priority": 3,
                                "name": "Cho feed on dinh",
                                "type": "PAUSE",
                                "pauseDuration": 1600,
                            },
                            "gestureFingers": [],
                            "intentExtras": [],
                            "eventsToggle": [],
                        },
                    ],
                },
                {
                    "event": {
                        "id": 20,
                        "scenarioId": 1,
                        "name": "Tu cuon khi bai dai chua thay nut Like",
                        "conditionOperator": 1,
                        "priority": 1,
                        "enabledOnStart": True,
                        "type": "TRIGGER_EVENT",
                    },
                    "conditions": [
                        {
                            "id": 201,
                            "eventId": 20,
                            "name": "Hen gio cuon moi 4.5 giay",
                            "type": "ON_TIMER_REACHED",
                            "priority": 0,
                            "timerValueMs": 4500,
                            "restartWhenReached": True,
                        }
                    ],
                    "actions": [
                        {
                            "action": {
                                "id": 2001,
                                "eventId": 20,
                                "priority": 0,
                                "name": "Cuon xuong tim bai viet moi",
                                "type": "GESTURE",
                            },
                            "gestureFingers": [
                                {
                                    "finger": {
                                        "id": 2010,
                                        "actionId": 2001,
                                        "index": 0,
                                        "startTimeMs": 0,
                                    },
                                    "motions": [
                                        {
                                            "id": 3010,
                                            "fingerId": 2010,
                                            "index": 0,
                                            "motionType": "PRESS",
                                            "xCoordinateType": "LITERAL",
                                            "yCoordinateType": "LITERAL",
                                            "xLiteral": 540,
                                            "yLiteral": 1450,
                                            "xOffsetCoordinateType": "LITERAL",
                                            "yOffsetCoordinateType": "LITERAL",
                                            "xOffsetLiteral": 0,
                                            "yOffsetLiteral": 0,
                                        },
                                        {
                                            "id": 3011,
                                            "fingerId": 2010,
                                            "index": 1,
                                            "motionType": "MOVE",
                                            "durationMs": 380,
                                            "xCoordinateType": "LITERAL",
                                            "yCoordinateType": "LITERAL",
                                            "xLiteral": 540,
                                            "yLiteral": 650,
                                            "xOffsetCoordinateType": "LITERAL",
                                            "yOffsetCoordinateType": "LITERAL",
                                            "xOffsetLiteral": 0,
                                            "yOffsetLiteral": 0,
                                        },
                                        {
                                            "id": 3012,
                                            "fingerId": 2010,
                                            "index": 2,
                                            "motionType": "RELEASE",
                                        },
                                    ],
                                }
                            ],
                            "intentExtras": [],
                            "eventsToggle": [],
                        },
                        {
                            "action": {
                                "id": 2002,
                                "eventId": 20,
                                "priority": 1,
                                "name": "Cho nap bai moi",
                                "type": "PAUSE",
                                "pauseDuration": 1200,
                            },
                            "gestureFingers": [],
                            "intentExtras": [],
                            "eventsToggle": [],
                        },
                    ],
                },
            ],
            "counters": [],
        },
    }


def main() -> None:
    if not TEMPLATE_PNG.exists():
        raise FileNotFoundError(f"Missing template image: {TEMPLATE_PNG}")

    payload = build_scenario_backup()
    json_bytes = json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")

    SCENARIO_DIR.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(OUTPUT_ZIP, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("1/1.json", json_bytes)
        zf.write(TEMPLATE_PNG, arcname="1/Condition_101.png")

    print(f"Built {OUTPUT_ZIP} ({OUTPUT_ZIP.stat().st_size} bytes)")


if __name__ == "__main__":
    main()

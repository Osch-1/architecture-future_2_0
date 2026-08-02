#!/usr/bin/env python3
"""Генератор технологического радара из radar.json.

Собирает два артефакта:
  * tech-radar.svg          — визуализация радара (4 квадранта x 4 кольца);
  * ../01-tech-radar.md     — таблица радара между маркерами RADAR:BEGIN/RADAR:END.

Зависимостей нет — только стандартная библиотека, поэтому сборка воспроизводима
на любой машине и в CI. Размещение точек детерминировано (никакого случайного
разброса), значит повторный запуск даёт байт в байт тот же результат.

Использование:
    python build_radar.py            собрать артефакты
    python build_radar.py --check    проверить radar.json и пересобрать артефакты
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOURCE = HERE / "radar.json"
SVG_OUT = HERE / "tech-radar.svg"
MD_OUT = HERE.parent / "01-tech-radar.md"

MD_BEGIN = "<!-- RADAR:BEGIN — таблица генерируется radar/build_radar.py, руками не править -->"
MD_END = "<!-- RADAR:END -->"

RINGS = ["Adopt", "Trial", "Assess", "Hold"]
# У Adopt задан внутренний радиус: у самого центра длина дуги стремится
# к нулю и точки наезжают друг на друга.
RING_RADII = [(60, 200), (200, 300), (300, 385), (385, 450)]
RING_COLORS = ["#0b6e4f", "#1168bd", "#b38600", "#8b0000"]
QUADRANT_COLORS = ["#e8f3ee", "#e9f1fa", "#fbf5e6", "#fbeeee"]

STATUS_MARK = {
    "new": "новое",
    "moved-in": "поднялось",
    "moved-out": "опустилось",
    "no-change": "без изменений",
}

CX, CY, R_MAX = 520.0, 540.0, 450.0
SVG_W, SVG_H = 2080, 1180


# --------------------------------------------------------------------- загрузка


def load() -> dict:
    with SOURCE.open(encoding="utf-8") as fh:
        return json.load(fh)


def validate(data: dict) -> list[str]:
    """Возвращает список найденных проблем; пустой список означает успех."""
    problems: list[str] = []
    quadrants = data.get("quadrants", [])

    if len(quadrants) != 4:
        problems.append(f"ожидается ровно 4 квадранта, найдено {len(quadrants)}")
    if [r["name"] for r in data.get("rings", [])] != RINGS:
        problems.append(f"кольца должны быть перечислены как {RINGS}")

    seen_ids: set[int] = set()
    seen_names: set[str] = set()
    used_rings: set[str] = set()
    used_quadrants: set[str] = set()

    for entry in data.get("entries", []):
        label = entry.get("name") or f"<без имени, id={entry.get('id')}>"

        for field in ("id", "name", "quadrant", "ring", "rationale", "scenarios"):
            if not entry.get(field):
                problems.append(f"{label}: не заполнено поле '{field}'")

        if entry.get("id") in seen_ids:
            problems.append(f"{label}: идентификатор {entry['id']} не уникален")
        seen_ids.add(entry.get("id"))

        if entry.get("name") in seen_names:
            problems.append(f"{label}: имя не уникально")
        seen_names.add(entry.get("name"))

        if entry.get("ring") not in RINGS:
            problems.append(f"{label}: недопустимое кольцо '{entry.get('ring')}'")
        else:
            used_rings.add(entry["ring"])

        if entry.get("quadrant") not in quadrants:
            problems.append(f"{label}: недопустимый квадрант '{entry.get('quadrant')}'")
        else:
            used_quadrants.add(entry["quadrant"])

        if entry.get("status") not in STATUS_MARK:
            problems.append(f"{label}: недопустимый статус '{entry.get('status')}'")

        for scenario in entry.get("scenarios", []):
            if not re.fullmatch(r"BS-[1-6]", scenario):
                problems.append(f"{label}: '{scenario}' не является идентификатором бизнес-сценария")

    if len(data.get("entries", [])) < 30:
        problems.append("на радаре должно быть не менее 30 элементов")
    for ring in RINGS:
        if ring not in used_rings:
            problems.append(f"кольцо '{ring}' не содержит ни одного элемента")
    for quadrant in quadrants:
        if quadrant not in used_quadrants:
            problems.append(f"квадрант '{quadrant}' не содержит ни одного элемента")

    return problems


# ------------------------------------------------------------------ размещение


def place(data: dict) -> dict[int, tuple[float, float]]:
    """Детерминированные координаты точек.

    Внутри пары «квадрант + кольцо» элементы раскладываются равномерно по углу,
    а по радиусу разносятся на три дорожки, чтобы точки не наезжали друг на друга.
    """
    tracks = (0.22, 0.54, 0.84)
    positions: dict[int, tuple[float, float]] = {}
    quadrants = data["quadrants"]

    for q_index, quadrant in enumerate(quadrants):
        angle_from = q_index * 90 + 6
        angle_to = q_index * 90 + 84

        for r_index, ring in enumerate(RINGS):
            group = [e for e in data["entries"] if e["quadrant"] == quadrant and e["ring"] == ring]
            if not group:
                continue

            r_from, r_to = RING_RADII[r_index]
            band = r_to - r_from
            step = (angle_to - angle_from) / (len(group) + 1)

            for i, entry in enumerate(group, start=1):
                angle = math.radians(angle_from + step * i)
                radius = r_from + band * tracks[(i - 1) % len(tracks)]
                positions[entry["id"]] = (
                    CX + radius * math.cos(angle),
                    CY - radius * math.sin(angle),
                )

    return positions


# ------------------------------------------------------------------------- SVG


def esc(text: str) -> str:
    return (
        text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )


def build_svg(data: dict) -> str:
    positions = place(data)
    quadrants = data["quadrants"]
    parts: list[str] = []

    parts.append(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{SVG_W}" height="{SVG_H}" '
        f'viewBox="0 0 {SVG_W} {SVG_H}" font-family="Segoe UI, Arial, sans-serif">'
    )
    parts.append(f'<rect width="{SVG_W}" height="{SVG_H}" fill="#ffffff"/>')
    parts.append(
        f'<text x="40" y="46" font-size="26" font-weight="700" fill="#111111">'
        f'{esc(data["title"])} — {esc(data["version"])}</text>'
    )

    # секторы квадрантов
    for q_index in range(4):
        a0 = math.radians(q_index * 90)
        a1 = math.radians(q_index * 90 + 90)
        x0, y0 = CX + R_MAX * math.cos(a0), CY - R_MAX * math.sin(a0)
        x1, y1 = CX + R_MAX * math.cos(a1), CY - R_MAX * math.sin(a1)
        parts.append(
            f'<path d="M {CX:.1f} {CY:.1f} L {x0:.1f} {y0:.1f} '
            f'A {R_MAX} {R_MAX} 0 0 0 {x1:.1f} {y1:.1f} Z" '
            f'fill="{QUADRANT_COLORS[q_index]}" stroke="#ffffff" stroke-width="2"/>'
        )

    # кольца
    for r_index, (_, r_to) in enumerate(RING_RADII):
        parts.append(
            f'<circle cx="{CX}" cy="{CY}" r="{r_to}" fill="none" '
            f'stroke="#b9c2cc" stroke-width="1.5"/>'
        )
        parts.append(
            f'<text x="{CX}" y="{CY - r_to + 26:.0f}" text-anchor="middle" font-size="17" '
            f'font-weight="700" fill="{RING_COLORS[r_index]}" opacity="0.75">'
            f'{RINGS[r_index]}</text>'
        )

    # подписи квадрантов по углам круга
    corners = [
        (CX + R_MAX - 10, CY - R_MAX - 14, "end"),
        (CX - R_MAX + 10, CY - R_MAX - 14, "start"),
        (CX - R_MAX + 10, CY + R_MAX + 30, "start"),
        (CX + R_MAX - 10, CY + R_MAX + 30, "end"),
    ]
    for q_index, quadrant in enumerate(quadrants):
        x, y, anchor = corners[q_index]
        parts.append(
            f'<text x="{x:.0f}" y="{y:.0f}" text-anchor="{anchor}" font-size="18" '
            f'font-weight="700" fill="#333333">{esc(quadrant)}</text>'
        )

    # точки
    for entry in data["entries"]:
        x, y = positions[entry["id"]]
        color = RING_COLORS[RINGS.index(entry["ring"])]
        parts.append(
            f'<circle cx="{x:.1f}" cy="{y:.1f}" r="13" fill="{color}" '
            f'stroke="#ffffff" stroke-width="2"><title>{esc(entry["name"])}</title></circle>'
        )
        parts.append(
            f'<text x="{x:.1f}" y="{y + 5:.1f}" text-anchor="middle" font-size="13" '
            f'font-weight="700" fill="#ffffff">{entry["id"]}</text>'
        )

    # Легенда повторяет геометрию радара: квадрант 0 — вверху справа, 1 — вверху слева,
    # 2 — внизу слева, 3 — внизу справа. Иначе список не совпадает с картинкой.
    legend_slot = {0: (1570, 90), 1: (1060, 90), 2: (1060, 640), 3: (1570, 640)}
    for q_index, quadrant in enumerate(quadrants):
        x, y = legend_slot[q_index]
        parts.append(
            f'<text x="{x}" y="{y}" font-size="17" font-weight="700" fill="#111111">'
            f'{esc(quadrant)}</text>'
        )
        y += 26
        for r_index, ring in enumerate(RINGS):
            group = [e for e in data["entries"] if e["quadrant"] == quadrant and e["ring"] == ring]
            if not group:
                continue
            parts.append(
                f'<text x="{x}" y="{y}" font-size="14" font-weight="700" '
                f'fill="{RING_COLORS[r_index]}">{ring}</text>'
            )
            y += 20
            for entry in group:
                name = entry["name"]
                if len(name) > 46:
                    name = name[:44] + "…"
                parts.append(
                    f'<text x="{x + 14}" y="{y}" font-size="13.5" fill="#333333">'
                    f'{entry["id"]}. {esc(name)}</text>'
                )
                y += 19
            y += 8

    parts.append("</svg>")
    return "\n".join(parts) + "\n"


# -------------------------------------------------------------------- markdown


def build_table(data: dict) -> str:
    lines: list[str] = []
    for quadrant in data["quadrants"]:
        lines.append(f"### Квадрант: {quadrant}")
        lines.append("")
        lines.append("| № | Технология | Кольцо | Движение | Поддерживаемые сценарии | Решение и обоснование |")
        lines.append("|---|---|---|---|---|---|")
        for ring in RINGS:
            for entry in data["entries"]:
                if entry["quadrant"] != quadrant or entry["ring"] != ring:
                    continue
                lines.append(
                    "| {id} | {name} | **{ring}** | {status} | {scenarios} | {rationale} |".format(
                        id=entry["id"],
                        name=entry["name"],
                        ring=entry["ring"],
                        status=STATUS_MARK[entry["status"]],
                        scenarios=", ".join(entry["scenarios"]),
                        rationale=entry["rationale"],
                    )
                )
        lines.append("")
    return "\n".join(lines)


def inject_table(data: dict) -> None:
    table = build_table(data)
    text = MD_OUT.read_text(encoding="utf-8")
    if MD_BEGIN not in text or MD_END not in text:
        raise SystemExit(f"в {MD_OUT.name} отсутствуют маркеры RADAR:BEGIN / RADAR:END")
    head, rest = text.split(MD_BEGIN, 1)
    _, tail = rest.split(MD_END, 1)
    MD_OUT.write_text(
        f"{head}{MD_BEGIN}\n\n{table}\n{MD_END}{tail}", encoding="utf-8", newline="\n"
    )


# ------------------------------------------------------------------------ main


def main() -> int:
    parser = argparse.ArgumentParser(description="Сборка технологического радара")
    parser.add_argument("--check", action="store_true", help="проверить radar.json перед сборкой")
    args = parser.parse_args()

    data = load()

    if args.check:
        problems = validate(data)
        if problems:
            print("radar.json не прошёл проверку:", file=sys.stderr)
            for problem in problems:
                print(f"  - {problem}", file=sys.stderr)
            return 1
        print(f"radar.json корректен: {len(data['entries'])} элементов, "
              f"{len(data['quadrants'])} квадранта, {len(RINGS)} кольца")

    SVG_OUT.write_text(build_svg(data), encoding="utf-8", newline="\n")
    if MD_OUT.exists():
        inject_table(data)
        print(f"собрано: {SVG_OUT.name}, таблица в {MD_OUT.name}")
    else:
        print(f"собрано: {SVG_OUT.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


// Adapt Herdr's glyph boxes to the RGBA strips exported by Whisker Quest.
// Keep multi-glyph runs (damage numbers, labels, and screen effects) intact.
function questStage(input, width) {
  const party = input.members.map(m => ({
    ...m, ch: ROSTER[m.cat], anim: animFor(m.st, {kind: m.kinds[0]})
  }));
  const sc = plan(party, input.scene, input.night, width, input.pick + hash(input.tab));
  const indices = new Map();
  const items = sc.items.map(it => {
    const spec = LAYERS[it.family];
    if (!indices.has(spec)) {
      const map = new Map();
      for (const [first, n, advance] of spec.adv) {
        if (first === spec.base + 0x400) continue;
        for (let i = 0; i < n; ++i) map.set(first+i, [map.size, advance]);
      }
      indices.set(spec, map);
    }
    const frames = it.frames.map(glyphs => {
      if (glyphs === " ") return null;
      const runs = [];
      for (const char of glyphs) {
        const cp = char.codePointAt(0);
        const glyph = indices.get(spec).get(cp);
        if (!glyph) throw Error("Missing glyph in " + it.family + ": " + cp);
        runs.push(...glyph);
      }
      return runs;
    });
    return {sheet: it.family.split(" ")[1].toLowerCase(), x: it.x, y: it.y,
            ms: it.ms, frames};
  });
  return JSON.stringify({width, mode:sc.mode, items, title: sc.title || [],
                         log: sc.log || [], step:STEP, turns:sc.turns || []});
}

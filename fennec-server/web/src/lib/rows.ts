// The table's rows never move under the user (README, One take after another; REVIEW.md 4): a row
// answered here stays where it was, even when the server's filter no longer lists it, until the
// sort, the filter or the search changes.

/**
 * The rows to show: the server's, in its order, with each kept row that the server no longer lists
 * put back after the row it followed before.
 */
export function keepInPlace(shown: readonly string[], server: readonly string[], kept: ReadonlySet<string>): string[] {
  const out = [...server];
  const present = new Set(server);
  for (let i = 0; i < shown.length; i++) {
    const id = shown[i];
    if (present.has(id) || !kept.has(id)) continue;
    let after = -1;
    for (let j = i - 1; j >= 0; j--) {
      after = out.indexOf(shown[j]);
      if (after !== -1) break;
    }
    out.splice(after + 1, 0, id); // after nothing still shown: first

    present.add(id);
  }
  return out;
}

/** The next row after `from` that is not looked at yet, or -1 (REVIEW.md 4). */
export function nextToLookAt(rows: readonly { lookedAt: boolean }[], from: number): number {
  for (let i = from + 1; i < rows.length; i++) if (!rows[i].lookedAt) return i;
  return -1;
}

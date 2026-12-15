export const openRouterUrl = "https://openrouter.ai/api/v1";
export const openRouterMetadata = {
  "HTTP-Referer": "https://loliexpress.com",
  "X-Title": "LoliExpress ERP",
};

type CatalogEntry = {
  id?: unknown;
  name?: unknown;
  architecture?: { modality?: unknown };
  context_length?: unknown;
  pricing?: { prompt?: unknown; completion?: unknown };
};

export function selectOpenRouterModels(entries: CatalogEntry[]) {
  const cost = (price: unknown) => {
    const value = typeof price === "string" && price.trim() ? Number(price) : NaN;
    return Number.isFinite(value) && value >= 0 ? value : Infinity;
  };
  const models = entries
    .filter((row) =>
      typeof row?.id === "string" && /^[A-Za-z0-9_.:/-]{1,128}$/.test(row.id) &&
      row.architecture?.modality === "text->text" &&
      typeof row.context_length === "number" && row.context_length > 8000
    )
    .map((row) => ({
      id: row.id as string,
      name: typeof row.name === "string" && row.name.trim() ? row.name.trim() : row.id as string,
      cost: cost(row.pricing?.prompt) + cost(row.pricing?.completion),
    }))
    .sort((a, b) => (a.cost - b.cost) || a.id.localeCompare(b.id));
  return Array.from(new Map(models.map(({ id, name }) => [id, { id, name }])).values());
}

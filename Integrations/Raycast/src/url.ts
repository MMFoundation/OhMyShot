/**
 * The URL of an OhMyShot command: `<scheme>://<command>?<parameters>`, with CleanShot X's command names and
 * parameters. Values are percent-encoded, a space as %20 and a plus as %2B: the app reads the query as
 * URLComponents does, which never turns "+" into a space. Parameters with no value are left out.
 */
export function commandURL(
  scheme: string,
  command: string,
  parameters: Record<string, string | undefined> = {},
): string {
  const query = Object.entries(parameters)
    .filter((entry): entry is [string, string] => entry[1] !== undefined && entry[1] !== "")
    .map(([name, value]) => `${encodeURIComponent(name)}=${encodeURIComponent(value)}`)
    .join("&");
  return `${scheme}://${command}${query ? `?${query}` : ""}`;
}

export function captureFormulaURL(scheme: string): string {
  return commandURL(scheme, "capture-formula");
}

export function runPresetURL(scheme: string, preset: string): string {
  const value = preset.trim();
  if (!value) throw new Error("Enter a preset name or UUID.");
  const isUUID = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
  return commandURL(scheme, "run-preset", isUUID ? { id: value } : { name: value });
}

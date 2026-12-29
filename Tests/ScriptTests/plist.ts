/** An XML property list with text and true or false, which is all that the fixtures need. */
export function plist(values: Record<string, string | boolean>): string {
  const entries = Object.entries(values).map(([key, value]) => {
    const shown = typeof value === "boolean" ? `<${value}/>` : `<string>${value}</string>`;
    return `<key>${key}</key>${shown}`;
  });
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>${entries.join("")}</dict></plist>
`;
}

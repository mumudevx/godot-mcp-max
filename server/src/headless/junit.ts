/**
 * Reader for the JUnit XML GUT writes (-gjunit_xml_file):
 *
 *     <testsuites name="GutTests" failures="1" tests="6">
 *       <testsuite name="test/unit/test_math.gd" tests="4" failures="1" skipped="1" time="...">
 *         <testcase name="test_fails" assertions="1" status="fail" classname="test/unit/test_math.gd" time="...">
 *           <failure message="failed"><![CDATA[[4] expected to equal [5]: ...\n  at line 7]]></failure>
 *         </testcase>
 *         <testcase name="test_pending" assertions="0" status="pending" ...><skipped message="pending"><![CDATA[...]]></skipped></testcase>
 *         <testcase name="test_x" assertions="0" status="no asserts" .../>
 *
 * An inner test class is a suite named "<script>.<InnerClass>". Status is
 * "pass", "fail", "pending" or "no asserts" (risky).
 */

export interface JUnitCase {
  /** res:// path of the test script. */
  script: string;
  inner_class?: string;
  test: string;
  status: string;
  assertions: number;
  time: number;
  failure?: string;
  skipped?: string;
}

export interface JUnitReport {
  suites: number;
  cases: JUnitCase[];
}

function decodeEntities(text: string): string {
  return text
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&#(\d+);/g, (_m, d: string) => String.fromCodePoint(Number(d)))
    .replace(/&#x([0-9a-fA-F]+);/g, (_m, h: string) => String.fromCodePoint(Number.parseInt(h, 16)))
    .replace(/&amp;/g, "&");
}

function attributes(tag: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const m of tag.matchAll(/([\w:-]+)\s*=\s*"([^"]*)"/g)) out[m[1] as string] = decodeEntities(m[2] as string);
  return out;
}

function body(text: string): string {
  const cdata = /<!\[CDATA\[([\s\S]*?)\]\]>/.exec(text);
  return (cdata ? (cdata[1] as string) : decodeEntities(text.replace(/<[^>]*>/g, ""))).trim();
}

/** Splits a suite name into the script's res:// path and the inner class. */
export function splitSuiteName(name: string): { script: string; inner_class?: string } {
  const m = /^(.*\.gd)(?:\.(\w+))?$/.exec(name);
  const file = m ? (m[1] as string) : name;
  const script = file.startsWith("res://") ? file : `res://${file}`;
  return m?.[2] ? { script, inner_class: m[2] } : { script };
}

export function parseJUnit(xml: string): JUnitReport {
  const cases: JUnitCase[] = [];
  let suites = 0;
  for (const suite of xml.matchAll(/<testsuite\b([^>]*?)(\/>|>([\s\S]*?)<\/testsuite>)/g)) {
    suites++;
    const suiteName = attributes(suite[1] as string).name ?? "";
    const where = splitSuiteName(suiteName);
    const inner = suite[3] ?? "";
    for (const tc of inner.matchAll(/<testcase\b([^>]*?)(\/>|>([\s\S]*?)<\/testcase>)/g)) {
      const attrs = attributes(tc[1] as string);
      const content = tc[3] ?? "";
      const entry: JUnitCase = {
        ...where,
        test: attrs.name ?? "",
        status: attrs.status ?? "",
        assertions: Number(attrs.assertions ?? 0) || 0,
        time: Number(attrs.time ?? 0) || 0,
      };
      const failure = /<(failure|error)\b[^>]*?(?:\/>|>([\s\S]*?)<\/\1>)/.exec(content);
      if (failure) {
        entry.failure = body(failure[2] ?? "") || attributes(failure[0]).message || "failed";
        if (!entry.status) entry.status = "fail";
      }
      const skipped = /<skipped\b[^>]*?(?:\/>|>([\s\S]*?)<\/skipped>)/.exec(content);
      if (skipped) {
        entry.skipped = body(skipped[1] ?? "") || attributes(skipped[0]).message || "";
        if (!entry.status) entry.status = "pending";
      }
      if (!entry.status) entry.status = "pass";
      cases.push(entry);
    }
  }
  return { suites, cases };
}

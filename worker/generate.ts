import { Eta } from "eta";

interface WorkerConfig {
  hostname: string;
  interface: string;
  node_ip: string;
}

const configPath = Bun.argv[2] ?? "worker/env.json";
const outputDir = Bun.argv[3] ?? "output/worker";
const raw = (await Bun.file(configPath).json()) as Partial<WorkerConfig> | null;

if (!raw || typeof raw !== "object") {
  throw new Error(`${configPath} must contain a JSON object`);
}

for (const key of ["hostname", "interface", "node_ip"] as const) {
  if (typeof raw[key] !== "string" || raw[key].length === 0) {
    throw new Error(`${key} must be a non-empty string`);
  }
}

const config = raw as WorkerConfig;
if (config.hostname.length > 63 || !/^[a-z0-9]([-a-z0-9]*[a-z0-9])?$/.test(config.hostname)) {
  throw new Error("hostname must be a lowercase RFC 1123 label of at most 63 characters");
}

const ipMatch = /^192\.168\.249\.(\d{1,3})$/.exec(config.node_ip);
const host = ipMatch ? Number(ipMatch[1]) : 0;
if (!ipMatch || String(host) !== ipMatch[1] || host < 10 || host > 49) {
  throw new Error("node_ip must be an address from 192.168.249.10 through 192.168.249.49");
}

const values = { ...config, lan_address: `${config.node_ip}/25` };
const eta = new Eta({ autoTrim: false });
await Bun.$`mkdir -p ${outputDir}`;

async function render(templateName: string, outputName: string, mode: string) {
  const template = await Bun.file(`${import.meta.dir}/templates/${templateName}`).text();
  const target = `${outputDir}/${outputName}`;
  await Bun.write(target, eta.renderString(template, values));
  await Bun.$`chmod ${mode} ${target}`;
  console.log(`Generated ${target}`);
}

await Bun.write(`${outputDir}/hostname`, `${config.hostname}\n`);
await Bun.$`chmod 644 ${outputDir}/hostname`;
console.log(`Generated ${outputDir}/hostname`);

await render("k3s-config.yaml.eta", "k3s-config.yaml", "600");
await render("lan.nmconnection.eta", "lan.nmconnection", "600");

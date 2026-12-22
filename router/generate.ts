import { Eta } from "eta";

interface RouterConfig {
  onboard_interface: string;
  wan_interface: string;
  lan_interfaces: string[];
  lan_address: string;
  pppoe_username: string;
  pppoe_password: string;
}

const configPath = Bun.argv[2] ?? "router/env.json";
const outputDir = Bun.argv[3] ?? "output/router/network";
const templateDir = `${import.meta.dir}/templates`;
const raw = (await Bun.file(configPath).json()) as Partial<RouterConfig> | null;

if (!raw || typeof raw !== "object") {
  throw new Error(`${configPath} must contain a JSON object`);
}

const stringKeys = [
  "onboard_interface",
  "wan_interface",
  "lan_address",
  "pppoe_username",
  "pppoe_password",
] as const;

for (const key of stringKeys) {
  if (typeof raw[key] !== "string" || raw[key].length === 0) {
    throw new Error(`${key} must be a non-empty string`);
  }
}

if (
  !Array.isArray(raw.lan_interfaces) ||
  raw.lan_interfaces.length !== 4 ||
  !raw.lan_interfaces.every((name) => typeof name === "string" && name.length > 0)
) {
  throw new Error("lan_interfaces must contain exactly four interface names");
}

const config = raw as RouterConfig;
const interfaces = [
  config.onboard_interface,
  config.wan_interface,
  ...config.lan_interfaces,
];

if (new Set(interfaces).size !== interfaces.length) {
  throw new Error("interface names must be unique");
}
if (/[\r\n]/.test(config.pppoe_username + config.pppoe_password)) {
  throw new Error("PPPoE credentials cannot contain newlines");
}

const eta = new Eta({ autoTrim: false });
await Bun.$`mkdir -p ${outputDir}`;

async function render(templateName: string, outputName: string, values: object) {
  const template = await Bun.file(`${templateDir}/${templateName}`).text();
  const rendered = eta.renderString(template, values);
  const target = `${outputDir}/${outputName}`;
  await Bun.write(target, rendered);
  await Bun.$`chmod 600 ${target}`;
  console.log(`Generated ${target}`);
}

await render("br-lan.nmconnection.eta", "br-lan.nmconnection", config);

// The four-port NIC plus onboard Ethernet are five ports of the same bridge.
const bridgeInterfaces = [...config.lan_interfaces, config.onboard_interface];
for (const [index, interfaceName] of bridgeInterfaces.entries()) {
  const portIndex = index + 1;
  await render("br-port.nmconnection.eta", `br-port-${portIndex}.nmconnection`, {
    ...config,
    port_id: `br-port-${portIndex}`,
    port_index: portIndex,
    port_interface: interfaceName,
  });
}

await render("isp1.nmconnection.eta", "isp1.nmconnection", config);

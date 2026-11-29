import { defineRailway, github, project, service, volume } from "railway/iac";

export const partial = "whatsapp-mcp";

export default defineRailway(() => {
  const dataVolume = volume("whatsapp-mcp-volume", {
    region: "us-west2",
    sizeMB: 5000,
  });
  const whatsappMcp = service("whatsapp-mcp", {
    source: github("bchojniak/whatsapp-mcp", {
      branch: "main",
      checkSuites: false,
      rootDirectory: "/",
    }),
    build: { buildEnvironment: "V3", builder: "DOCKERFILE", dockerfilePath: "Dockerfile" },
    replicas: { "us-west2": 1 },
    deploy: {
      overlapSeconds: 0,
      restartPolicyType: "ON_FAILURE",
      restartPolicyMaxRetries: 10,
    },
    volumeMounts: { "/data": dataVolume },
  });

  return project("whatsapp-mcp", {
    variables: { managed: false },
    resources: [dataVolume, whatsappMcp],
  });
});

import { defineConfig, globalIgnores } from "eslint/config";
import nextVitals from "eslint-config-next/core-web-vitals";
import nextTs from "eslint-config-next/typescript";

const eslintConfig = defineConfig([
  ...nextVitals,
  ...nextTs,
  // Surface newly enabled compiler checks on legacy components while keeping
  // dependency security maintenance independent of component refactoring.
  {
    files: ["app/dashboard/ApplyWizardModal.tsx"],
    rules: { "react-hooks/preserve-manual-memoization": "warn" },
  },
  {
    files: ["app/onboarding/OnboardingClient.tsx"],
    rules: { "react-hooks/set-state-in-effect": "warn" },
  },
  // Override default ignores of eslint-config-next.
  globalIgnores([
    // Default ignores of eslint-config-next:
    ".next/**",
    "out/**",
    "build/**",
    "next-env.d.ts",
    "transfer/**",
  ]),
]);

export default eslintConfig;

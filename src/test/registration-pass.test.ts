import { expect, it } from "vitest";
import { getPassToken } from "../lib/registrationPass";

it("shows a pass for a confirmed registration at a published or ongoing event", () => {
  expect(getPassToken("confirmed", "published", "token")).toBe("token");
  expect(getPassToken("confirmed", "ongoing", "token")).toBe("token");
});

it("hides stale tokens for cancelled registrations and unavailable events", () => {
  expect(getPassToken("cancelled", "published", "token")).toBeNull();
  expect(getPassToken("confirmed", "cancelled", "token")).toBeNull();
  expect(getPassToken("confirmed", undefined, "token")).toBeNull();
  expect(getPassToken("confirmed", "published", null)).toBeNull();
});

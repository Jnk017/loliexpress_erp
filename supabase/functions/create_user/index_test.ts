import { assertEquals } from "jsr:@std/assert";
import { validateCreateUserPayload } from "./index.ts";

Deno.test("create_user refuses administrator-supplied passwords", () => {
  assertEquals(
    validateCreateUserPayload({
      email: "user@example.com",
      role: "sales_rep",
      password: "secret",
    }),
    "Use the temporary password field",
  );
});

Deno.test("create_user refuses unknown and admin roles", () => {
  assertEquals(
    validateCreateUserPayload({ email: "user@example.com", role: "admin" }),
    "Invalid role",
  );
  assertEquals(
    validateCreateUserPayload({ email: "user@example.com", role: "unknown" }),
    "Invalid role",
  );
});

Deno.test("create_user rejects malformed email addresses", () => {
  assertEquals(
    validateCreateUserPayload({ email: "invalid", role: "sales_rep" }),
    "Invalid email",
  );
});

Deno.test("create_user accepts every delegated application role", () => {
  for (
    const role of [
      "sales_rep",
      "warehouse_staff",
      "b2b_customer",
      "comptable",
      "acheteur",
      "delivery_agent",
    ]
  ) {
    assertEquals(
      validateCreateUserPayload({ email: "user@example.com", role }),
      null,
    );
  }
});

Deno.test("create_user supports only a strong explicit temporary password", () => {
  const identity = { email: "user@example.com", role: "sales_rep" };
  assertEquals(validateCreateUserPayload({ ...identity, temporary_password: "short" }), "Invalid temporary password");
  assertEquals(validateCreateUserPayload({ ...identity, temporary_password: "temporary93cX-example" }), null);
});

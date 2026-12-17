import { describe, it, expect } from "vitest";
import { coerceStringArray, coerceNumber } from "../src/utils/zod-coerce.js";

describe("coerceStringArray", () => {
  const schema = coerceStringArray();

  it("accepts a normal string array", () => {
    expect(schema.parse(["a", "b", "c"])).toEqual(["a", "b", "c"]);
  });

  it("coerces JSON string to array", () => {
    expect(schema.parse('["x","y"]')).toEqual(["x", "y"]);
  });

  it("rejects non-JSON string", () => {
    expect(() => schema.parse("not json")).toThrow();
  });

  it("rejects JSON string that is not an array", () => {
    expect(() => schema.parse('{"a":1}')).toThrow();
  });

  it("accepts empty array", () => {
    expect(schema.parse([])).toEqual([]);
  });

  it("coerces empty JSON array string", () => {
    expect(schema.parse("[]")).toEqual([]);
  });
});

describe("coerceNumber", () => {
  const schema = coerceNumber();

  it("accepts a number", () => {
    expect(schema.parse(42)).toBe(42);
  });

  it("coerces numeric string", () => {
    expect(schema.parse("30")).toBe(30);
  });

  it("coerces float string", () => {
    expect(schema.parse("3.14")).toBeCloseTo(3.14);
  });

  it("rejects non-numeric string", () => {
    expect(() => schema.parse("abc")).toThrow();
  });

  it("accepts zero", () => {
    expect(schema.parse(0)).toBe(0);
    expect(schema.parse("0")).toBe(0);
  });

  it("accepts negative numbers", () => {
    expect(schema.parse(-5)).toBe(-5);
    expect(schema.parse("-5")).toBe(-5);
  });
});

import { B2CourseClient } from "@b2course/api-client";

export function createApiClient(baseUrl = ""): B2CourseClient {
  return new B2CourseClient(baseUrl);
}

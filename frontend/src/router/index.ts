import { createRouter, createWebHistory } from "vue-router";
import LibraryView from "@/features/courses/LibraryView.vue";

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: "/", name: "library", component: LibraryView },
    {
      path: "/courses/:courseId",
      name: "course",
      component: () => import("@/features/courses/CourseView.vue"),
    },
    {
      path: "/courses/:courseId/chapters/:chapterId",
      name: "studio",
      component: () => import("@/features/studio/StudioView.vue"),
    },
    {
      path: "/plugins",
      name: "plugins",
      component: () => import("@/features/plugins/PluginsView.vue"),
    },
    {
      path: "/pipeline",
      name: "pipeline",
      component: () => import("@/features/pipeline/PipelineView.vue"),
    },
    { path: "/:pathMatch(.*)*", redirect: "/" },
  ],
});

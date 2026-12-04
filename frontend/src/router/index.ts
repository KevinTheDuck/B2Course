import { createRouter, createWebHistory } from "vue-router";
import LibraryView from "@/features/courses/LibraryView.vue";
import CourseView from "@/features/courses/CourseView.vue";
import StudioView from "@/features/studio/StudioView.vue";
import PluginsView from "@/features/plugins/PluginsView.vue";
import PipelineView from "@/features/pipeline/PipelineView.vue";

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: "/", name: "library", component: LibraryView },
    { path: "/courses/:courseId", name: "course", component: CourseView },
    {
      path: "/courses/:courseId/chapters/:chapterId",
      name: "studio",
      component: StudioView,
    },
    { path: "/plugins", name: "plugins", component: PluginsView },
    { path: "/pipeline", name: "pipeline", component: PipelineView },
    { path: "/:pathMatch(.*)*", redirect: "/" },
  ],
});

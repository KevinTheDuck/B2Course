import { createApp } from "vue";
import { createPinia } from "pinia";
import App from "./App.vue";
import { router } from "./router";

import "./styles/tokens.css";
import "./styles/primitives.css";
import "./styles/layout.css";
import "./styles/views.css";
import "./styles/agent.css";

const app = createApp(App);
app.use(createPinia());
app.use(router);
app.mount("#app");

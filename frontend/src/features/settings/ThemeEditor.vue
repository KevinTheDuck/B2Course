<script setup lang="ts">
import { computed, onUnmounted, reactive, ref } from "vue";
import AppIcon from "@/shared/components/AppIcon.vue";
import { useSettingsStore } from "@/features/settings/store";
import ThemeMiniWindow from "@/features/settings/ThemeMiniWindow.vue";
import {
  customToMeta,
  newCustomId,
  randomStops,
  stripLook,
  TEXTURES,
  textureLayers,
  type CustomPack,
  type TextureId,
} from "@/features/settings/customTheme";

/**
 * Create or edit a custom theme: five gradient colors, a texture and a name. The draft is applied
 * to the whole app while the editor is open; Cancel puts the previous theme back.
 */
const props = defineProps<{ editingId: string | null }>();
const emit = defineEmits<{ (e: "close"): void }>();

const settings = useSettingsStore();
const existing = props.editingId ? settings.state.customPacks.find((p) => p.id === props.editingId) : undefined;
const isNew = !existing;

const TEXTURE_SAMPLE_LAYERS = Object.fromEntries(
  TEXTURES.map((t) => {
    const tex = textureLayers(t.id, "#ffffff", 0.75, 0.55);
    return [
      t.id,
      {
        backgroundImage: tex.image,
        backgroundSize: tex.size,
        backgroundPosition: tex.position,
      },
    ];
  })
) as Record<TextureId, { backgroundImage: string; backgroundSize: string; backgroundPosition: string }>;

const randomTexture = (): TextureId => TEXTURES[Math.floor(Math.random() * (TEXTURES.length - 1))].id;
const draft = reactive<CustomPack>(
  existing
    ? { ...existing, stops: [...existing.stops] as CustomPack["stops"] }
    : { id: newCustomId(), name: "", stops: randomStops(), texture: randomTexture() }
);

const meta = computed(() => customToMeta(draft));
const look = computed(() => stripLook(draft.stops, draft.texture, 0.7));
const placeholder = computed(() => (isNew ? "My theme" : "Untitled"));
/** Bumped on shuffle so the swatches replay their flip. */
const shuffles = ref(0);

function setStop(k: number, hex: string) {
  if (/^#[0-9a-f]{6}$/i.test(hex)) draft.stops[k] = hex.toLowerCase();
}
function shuffle() {
  draft.stops = randomStops();
  shuffles.value++;
}
function reverse() {
  draft.stops = [...draft.stops].reverse() as CustomPack["stops"];
}

let done = false;
settings.draftPack = draft;

function close() {
  done = true;
  settings.draftPack = null;
  emit("close");
}
function save() {
  if (!draft.name.trim()) draft.name = placeholder.value;
  if (settings.saveCustomPack(draft)) close();
}
function cancel() {
  close();
}
function remove() {
  if (!existing) return;
  settings.deleteCustomPack(existing.id);
  close();
}
onUnmounted(() => {
  if (!done) settings.draftPack = null;
});
</script>

<template>
  <section class="te" aria-label="Theme editor">
    <div class="te-preview">
      <div class="te-strip" :style="{ background: look.gradient }">
        <span class="te-tex-clip" aria-hidden="true">
          <span
            class="te-tex"
            :class="{ drifting: look.driftY > 0 }"
            :style="[look.texStyle, look.driftY ? { '--drift-y': `${look.driftY}px`, top: `-${look.driftY}px` } : null]"
          />
          <span class="te-tex-fade" :style="look.fadeStyle" />
        </span>
        <span class="te-num mono" :style="{ color: look.ink }">{{ meta.effect }}</span>
        <Transition name="te-name" mode="out-in">
          <span :key="draft.name || placeholder" class="te-name" :style="{ color: look.ink }">
            {{ draft.name || placeholder }}
          </span>
        </Transition>
      </div>
      <div class="te-minis">
        <ThemeMiniWindow :pack="meta" mode="dark" />
        <ThemeMiniWindow :pack="meta" mode="light" />
      </div>
    </div>

    <div class="te-form">
      <div class="te-head">
        <span class="te-title">{{ isNew ? "New theme" : "Edit theme" }}</span>
      </div>

      <label class="te-field">
        <span class="te-label">Name</span>
        <input v-model="draft.name" class="input" maxlength="28" :placeholder="placeholder" aria-label="Theme name" />
      </label>

      <div class="te-field">
        <div class="te-row">
          <span class="te-label">Gradient</span>
          <span class="te-tools">
            <button type="button" class="btn xs btn-ghost" @click="reverse">
              <AppIcon name="refresh" :size="12" /> Reverse
            </button>
            <button type="button" class="btn xs" @click="shuffle">
              <AppIcon name="spark" :size="12" /> Shuffle
            </button>
          </span>
        </div>
        <div class="te-stops" :style="{ '--grad': look.gradientH }">
          <label
            v-for="(hex, k) in draft.stops"
            :key="`${k}-${shuffles}`"
            class="te-stop"
            :style="{ '--k': k }"
          >
            <input
              type="color"
              :value="hex"
              :aria-label="`Color ${k + 1} of 5`"
              @input="(e) => setStop(k, (e.target as HTMLInputElement).value)"
            />
            <span class="te-chip" :style="{ background: hex }" />
            <span class="te-hex mono">{{ hex.slice(1).toUpperCase() }}</span>
          </label>
        </div>
      </div>

      <div class="te-field">
        <span class="te-label">Texture</span>
        <div class="te-textures" role="radiogroup" aria-label="Texture">
          <button
            v-for="t in TEXTURES"
            :key="t.id"
            type="button"
            role="radio"
            class="te-texture"
            :class="{ on: draft.texture === t.id }"
            :aria-checked="draft.texture === t.id ? 'true' : 'false'"
            @click="draft.texture = t.id"
          >
            <span class="te-texture-sample" :style="{ backgroundImage: look.gradientDiag }" aria-hidden="true">
              <span class="te-texture-sample-tex" :style="TEXTURE_SAMPLE_LAYERS[t.id]" />
            </span>
            <span class="te-texture-label">{{ t.label }}</span>
          </button>
        </div>
      </div>

      <div class="te-actions">
        <button v-if="!isNew" type="button" class="btn sm btn-ghost te-delete" @click="remove">
          <AppIcon name="trash" :size="13" /> Delete
        </button>
        <span style="flex: 1" />
        <button type="button" class="btn sm" @click="cancel">Cancel</button>
        <button type="button" class="btn sm btn-primary" @click="save">
          <AppIcon name="check" :size="13" /> Save theme
        </button>
      </div>
    </div>
  </section>
</template>

<style scoped>
.te {
  display: grid;
  grid-template-columns: 150px minmax(0, 1fr);
  gap: 18px;
  padding: 14px;
  border: 1px solid var(--line-2);
  border-radius: var(--r);
  background: var(--panel-2);
}
@media (max-width: 640px) {
  .te { grid-template-columns: minmax(0, 1fr); }
}

.te-preview { display: flex; flex-direction: column; gap: 8px; }
.te-strip {
  position: relative;
  height: 196px;
  overflow: hidden;
  border-radius: var(--r-md);
  box-shadow: inset 0 0 0 1px rgba(255, 255, 255, 0.08), 0 0 0 1px var(--line);
  transition: background 0.4s var(--ease);
}
.te-tex-clip { position: absolute; inset: 0; overflow: hidden; pointer-events: none; }
.te-tex { position: absolute; inset: 0; }
.te-tex.drifting { will-change: transform; animation: te-drift 18s linear infinite; }
.te-tex-fade { position: absolute; inset: 0; pointer-events: none; }
.te-num {
  position: absolute;
  top: 8px;
  right: 8px;
  padding: 1px 6px;
  border: 1px solid currentColor;
  border-radius: var(--r-pill);
  font-size: 9.5px;
  opacity: 0.85;
}
.te-name {
  position: absolute;
  left: 12px;
  bottom: 12px;
  max-height: calc(100% - 44px);
  overflow: hidden;
  writing-mode: vertical-rl;
  transform: rotate(180deg);
  font-size: 24px;
  font-weight: 500;
  white-space: nowrap;
  text-overflow: ellipsis;
  text-shadow: 0 1px 10px rgba(0, 0, 0, 0.18);
}
.te-name-enter-active,
.te-name-leave-active { transition: opacity 0.14s var(--ease), translate 0.2s var(--ease); }
.te-name-enter-from { opacity: 0; translate: 0 -6px; }
.te-name-leave-to { opacity: 0; translate: 0 6px; }
.te-minis { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; }

.te-form { display: flex; flex-direction: column; gap: 14px; min-width: 0; }
.te-head { display: flex; align-items: center; justify-content: space-between; gap: 10px; }
.te-title { font-weight: 500; }
.te-field { display: flex; flex-direction: column; gap: 7px; }
.te-label { font-size: 0.8em; color: var(--fg-3); }
.te-row { display: flex; align-items: center; justify-content: space-between; }
.te-tools { display: inline-flex; gap: 6px; }

/* Five swatches over a bar of the gradient they make. */
.te-stops {
  position: relative;
  display: grid;
  grid-template-columns: repeat(5, minmax(0, 1fr));
  gap: 6px;
  padding-top: 4px;
}
.te-stops::before {
  content: "";
  position: absolute;
  left: 10%;
  right: 10%;
  top: 21px;
  height: 4px;
  border-radius: var(--r-pill);
  background: var(--grad);
  opacity: 0.9;
}
.te-stop {
  position: relative;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 5px;
  cursor: pointer;
  animation: te-flip 0.5s var(--spring) backwards;
  animation-delay: calc(var(--k) * 55ms);
}
.te-stop input {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  opacity: 0;
  cursor: pointer;
}
.te-chip {
  position: relative;
  width: 36px;
  height: 36px;
  border-radius: var(--r-sm);
  box-shadow: 0 0 0 1px var(--line-2), 0 0 0 3px var(--panel-2), 0 6px 14px rgba(0, 0, 0, 0.22);
  transition: transform 0.3s var(--spring), background-color 0.25s var(--ease);
}
.te-stop:hover .te-chip { transform: translateY(-2px) scale(1.06); }
.te-stop:focus-within .te-chip { box-shadow: 0 0 0 2px var(--info), 0 0 0 4px var(--panel-2); }
.te-hex { font-size: 0.72em; color: var(--fg-2); }

.te-textures { display: grid; grid-template-columns: repeat(5, minmax(0, 1fr)); gap: 6px; }
.te-texture {
  display: flex;
  flex-direction: column;
  gap: 4px;
  padding: 4px;
  border: 1px solid var(--line);
  border-radius: var(--r-sm);
  background: var(--panel);
  color: var(--fg-2);
  font: inherit;
  font-size: 0.74em;
  cursor: pointer;
  transition: border-color 0.18s, color 0.18s, transform 0.3s var(--spring);
}
.te-texture:hover { transform: translateY(-2px); color: var(--fg); border-color: var(--line-2); }
.te-texture.on { color: var(--fg); border-color: var(--accent); box-shadow: 0 0 0 1px var(--accent); }
.te-texture-sample {
  position: relative;
  overflow: hidden;
  display: block;
  height: 30px;
  border-radius: max(2px, calc(var(--r-sm) - 2px));
}
.te-texture-sample-tex {
  position: absolute;
  inset: -16px 0 0 0;
  transition: transform 0.6s var(--ease);
}
.te-texture:hover .te-texture-sample-tex { transform: translate3d(0, 14px, 0); }
.te-texture-label { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }

.te-actions { display: flex; align-items: center; gap: 8px; padding-top: 2px; }
.te-delete { color: var(--err); }

@keyframes te-flip {
  from { opacity: 0; transform: rotateY(80deg) scale(0.8); }
  to { opacity: 1; transform: none; }
}
@keyframes te-drift {
  from { transform: translate3d(0, 0, 0); }
  to { transform: translate3d(0, var(--drift-y, 0px), 0); }
}
</style>

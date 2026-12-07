<script setup lang="ts">
export type IconName =
  | "logo"
  | "search"
  | "play"
  | "test"
  | "sun"
  | "moon"
  | "gear"
  | "prev"
  | "next"
  | "arrow"
  | "download"
  | "upload"
  | "check"
  | "cross"
  | "sidebar"
  | "notes"
  | "code"
  | "folder"
  | "file"
  | "output"
  | "max"
  | "restore"
  | "refresh"
  | "hint"
  | "palette"
  | "vim"
  | "reader"
  | "runner"
  | "plus"
  | "trash"
  | "edit"
  | "close"
  | "copy"
  | "alert"
  | "eyeOff"
  | "send"
  | "spark"
  | "library"
  | "layers"
  | "plug"
  | "quill"
  | "panelClose"
  | "panelOpen"
  | "winMin"
  | "winMax"
  | "winRestore";

withDefaults(
  defineProps<{
    name: IconName;
    size?: number;
  }>(),
  { size: 15 }
);
/** Unique ids for the logo's gradient and mask (several logos can be on screen). */
const uid = `b2c-${Math.random().toString(36).slice(2, 9)}`;
</script>

<template>
  <svg
    v-if="name === 'logo'"
    class="b2c-mark"
    viewBox="0 0 32 32"
    :width="size"
    :height="size"
    aria-hidden="true"
  >
    <defs>
      <mask :id="`${uid}-m`" maskUnits="userSpaceOnUse" x="0" y="0" width="32" height="32">
        <rect width="32" height="32" fill="#fff" />
        <g stroke="#000" stroke-width="1.6" stroke-linecap="round">
          <path d="M8 13.1c1.5-.2 3 .1 4.4.8M8 17.1c1.5-.2 3 .1 4.4.8" />
        </g>
      </mask>
    </defs>
    <g fill="currentColor" stroke="currentColor" stroke-linejoin="round" :mask="`url(#${uid}-m)`">
      <!-- left page of an open book -->
      <path stroke-width="1.6" d="M15 9.6C11.6 7.6 8 7.1 4.6 7.7v16.8c3.4-.6 7 0 10.4 2z" />
      <!-- right page turned into a forward arrow: the book becomes a course -->
      <path stroke-width="2.6" d="M18.6 9.4 27.6 16.9 18.6 24.4z" />
    </g>
  </svg>

  <svg
    v-else-if="name === 'play'"
    :width="size"
    :height="size"
    viewBox="0 0 24 24"
    fill="currentColor"
    aria-hidden="true"
  >
    <path d="M7 5l12 7-12 7z" />
  </svg>

  <svg
    v-else
    :width="size"
    :height="size"
    viewBox="0 0 24 24"
    fill="none"
    stroke="currentColor"
    stroke-width="1.7"
    stroke-linecap="round"
    stroke-linejoin="round"
    aria-hidden="true"
  >
    <template v-if="name === 'search'">
      <circle cx="11" cy="11" r="7" />
      <path d="M20 20l-3.5-3.5" />
    </template>
    <template v-else-if="name === 'test'">
      <path d="M9 3h6M10 3v5l-5 9a2 2 0 0 0 1.7 3h10.6A2 2 0 0 0 19 17l-5-9V3" />
    </template>
    <template v-else-if="name === 'sun'">
      <circle cx="12" cy="12" r="4" />
      <path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4" />
    </template>
    <template v-else-if="name === 'moon'">
      <path d="M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z" />
    </template>
    <template v-else-if="name === 'gear'">
      <circle cx="12" cy="12" r="3" />
      <path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z" />
    </template>
    <template v-else-if="name === 'prev'"><path d="M15 6l-6 6 6 6" /></template>
    <template v-else-if="name === 'next'"><path d="M9 6l6 6-6 6" /></template>
    <template v-else-if="name === 'arrow'"><path d="M5 12h14M13 6l6 6-6 6" /></template>
    <template v-else-if="name === 'download'"><path d="M12 4v11M7 10l5 5 5-5M5 20h14" /></template>
    <template v-else-if="name === 'upload'"><path d="M12 20V9M7 14l5-5 5 5M5 4h14" /></template>
    <template v-else-if="name === 'check'"><path d="M5 12.5l4.5 4.5L19 7.5" /></template>
    <template v-else-if="name === 'cross' || name === 'close'"><path d="M6 6l12 12M18 6L6 18" /></template>
    <template v-else-if="name === 'library'"><rect x="4" y="4" width="6.5" height="6.5" rx="1.6" /><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.6" /><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.6" /><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="3.25" /></template>
    <template v-else-if="name === 'layers'"><path d="M12 3.5l8.5 4.5-8.5 4.5L3.5 8 12 3.5z" /><path d="M3.5 12.2l8.5 4.5 8.5-4.5M3.5 16.2l8.5 4.5 8.5-4.5" /></template>
    <template v-else-if="name === 'plug'"><path d="M9 3v4.5M15 3v4.5M6.5 7.5h11V11a5.5 5.5 0 0 1-11 0V7.5zM12 16.5V21" /></template>
    <template v-else-if="name === 'quill'"><path d="M20 4C13 4 7.5 8.5 6 15.5L4.5 20" /><path d="M6.6 13.5H12c4.2-1.6 6.8-5 8-9.5" /><path d="M8.5 10h6" /></template>
    <template v-else-if="name === 'panelClose'"><rect x="3" y="4" width="18" height="16" rx="2.5" /><path d="M9 4v16M16 9.5 13.5 12l2.5 2.5" /></template>
    <template v-else-if="name === 'panelOpen'"><rect x="3" y="4" width="18" height="16" rx="2.5" /><path d="M9 4v16M13.5 9.5 16 12l-2.5 2.5" /></template>
    <template v-else-if="name === 'winMin'"><path d="M6 12h12" /></template>
    <template v-else-if="name === 'winMax'"><rect x="6" y="6" width="12" height="12" rx="2" /></template>
    <template v-else-if="name === 'winRestore'"><rect x="5" y="9" width="10" height="10" rx="2" /><path d="M9 5h8a2 2 0 0 1 2 2v8" /></template>
    <template v-else-if="name === 'sidebar'"><rect x="3" y="4" width="18" height="16" rx="2" /><path d="M9 4v16" /></template>
    <template v-else-if="name === 'notes'"><path d="M4 20h4L19 9l-4-4L4 16v4z" /><path d="M13.5 6.5l4 4" /></template>
    <template v-else-if="name === 'code'"><path d="M8 8l-4 4 4 4M16 8l4 4-4 4M14 5l-4 14" /></template>
    <template v-else-if="name === 'folder'"><path d="M3 6a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6z" /></template>
    <template v-else-if="name === 'file'"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8l-5-5z" /><path d="M14 3v5h5" /></template>
    <template v-else-if="name === 'output'"><rect x="3" y="4" width="18" height="16" rx="2" /><path d="M3 14h18" /></template>
    <template v-else-if="name === 'max'"><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5" /></template>
    <template v-else-if="name === 'restore'"><path d="M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5" /></template>
    <template v-else-if="name === 'refresh'"><path d="M20 11a8 8 0 0 0-14.5-4.5M4 4v4h4M4 13a8 8 0 0 0 14.5 4.5M20 20v-4h-4" /></template>
    <template v-else-if="name === 'hint'"><path d="M9 18h6M10 21h4M12 3a6 6 0 0 0-3 11.2c.6.4 1 1.1 1 1.8h4c0-.7.4-1.4 1-1.8A6 6 0 0 0 12 3z" /></template>
    <template v-else-if="name === 'palette'"><circle cx="12" cy="12" r="9" /><circle cx="9" cy="10" r="1.2" /><circle cx="14" cy="9" r="1.2" /><circle cx="15" cy="14" r="1.2" /></template>
    <template v-else-if="name === 'vim'"><path d="M4 7l5 10L14 7M16 7h4M17 17h3" /></template>
    <template v-else-if="name === 'reader'"><path d="M4 5h6a2 2 0 0 1 2 2v12a2 2 0 0 0-2-2H4V5zM20 5h-6a2 2 0 0 0-2 2v12a2 2 0 0 1 2-2h6V5z" /></template>
    <template v-else-if="name === 'runner'"><path d="M13 3L5 14h6l-1 7 8-11h-6l1-7z" /></template>
    <template v-else-if="name === 'plus'"><path d="M12 5v14M5 12h14" /></template>
    <template v-else-if="name === 'trash'"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2l1-13M9 7V4h6v3" /></template>
    <template v-else-if="name === 'edit'"><path d="M4 20h4L19 9l-4-4L4 16v4z" /></template>
    <template v-else-if="name === 'copy'"><rect x="9" y="9" width="11" height="11" rx="2" /><path d="M5 15V6a2 2 0 0 1 2-2h8" /></template>
    <template v-else-if="name === 'alert'">
      <circle cx="12" cy="12" r="9" />
      <path d="M12 8v5M12 16h.01" />
    </template>
    <template v-else-if="name === 'eyeOff'">
      <path d="M3 3l18 18M10.6 10.6a2 2 0 0 0 2.8 2.8M9.9 5.1A10.4 10.4 0 0 1 12 5c6 0 9.5 7 9.5 7a16.8 16.8 0 0 1-3.1 4.3M6.6 6.6C4.2 8.3 2.5 12 2.5 12s3.5 7 9.5 7c1.4 0 2.7-.3 3.9-.8" />
    </template>
    <template v-else-if="name === 'spark'">
      <path d="M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8L12 3z" />
      <path d="M19 16l.7 2.3L22 19l-2.3.7L19 22l-.7-2.3L16 19l2.3-.7L19 16z" />
    </template>
    <template v-else-if="name === 'send'">
      <path d="M21 3L10 14M21 3l-6 18-4-7-7-4 17-7z" />
    </template>
  </svg>
</template>

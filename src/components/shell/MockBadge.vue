<template>
  <!-- mock 角标：仅存在于 VITE_API_MOCK=on 的构建，off 时 DOM 与纯应用零差异 -->
  <div v-if="isMock" class="pointer-events-none fixed right-4 bottom-4 z-50 text-right" data-testid="mock-flag">
    <UBadge color="warning" variant="solid" size="lg" icon="i-lucide-flask-conical" :label="t('common.mockFlag')" />
    <p class="mt-1 text-xs font-medium text-warning">{{ t('common.mockFlagHint') }}</p>
  </div>
</template>

<script lang="ts" setup>
import { useI18n } from 'vue-i18n'

const { t } = useI18n()

/**
 * 构建期常量，运行期不可切换：与 nuxt.config 的 alias 决策同源（VITE_API_MOCK），
 * 角标出现即代表 @/api 指向 mock 替身；生产构建默认未注入该变量，因此不会误亮。
 */
const isMock = import.meta.env.VITE_API_MOCK == 'on'
</script>

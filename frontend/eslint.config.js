import eslint from '@eslint/js'
import ts from 'typescript-eslint'
import globals from 'globals'

export default ts.config({ ignores: ['dist'] }, eslint.configs.recommended, ...ts.configs.recommended, {
  files: ['src/**/*.{ts,tsx}'],
  languageOptions: { globals: globals.browser },
})

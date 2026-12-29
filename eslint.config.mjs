import lwcPlugin from '@lwc/eslint-plugin-lwc';
import babelParser from '@babel/eslint-parser';

export default [
    {
        ignores: ['node_modules/**', 'coverage/**', '.sfdx/**', '.sf/**']
    },
    {
        files: ['force-app/main/default/lwc/**/*.js'],
        languageOptions: {
            parser: babelParser,
            parserOptions: {
                requireConfigFile: false,
                babelOptions: {
                    parserOpts: {
                        plugins: ['classProperties', ['decorators', { decoratorsBeforeExport: false }]]
                    }
                },
                ecmaVersion: 'latest',
                sourceType: 'module'
            },
            globals: {
                window: 'readonly',
                document: 'readonly',
                navigator: 'readonly',
                Blob: 'readonly',
                URL: 'readonly',
                CustomEvent: 'readonly',
                KeyboardEvent: 'readonly',
                console: 'readonly',
                setTimeout: 'readonly',
                clearTimeout: 'readonly'
            }
        },
        plugins: {
            '@lwc/lwc': lwcPlugin
        },
        rules: {
            'no-undef': 'error',
            'no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
            'no-console': 'warn',
            '@lwc/lwc/no-api-reassignments': 'error',
            '@lwc/lwc/no-async-operation': 'off',
            '@lwc/lwc/no-deprecated': 'error',
            '@lwc/lwc/no-document-query': 'error',
            '@lwc/lwc/no-inner-html': 'error',
            '@lwc/lwc/no-leading-uppercase-api-name': 'error',
            '@lwc/lwc/valid-api': 'error',
            '@lwc/lwc/valid-track': 'error',
            '@lwc/lwc/valid-wire': 'error'
        }
    },
    {
        files: ['force-app/main/default/lwc/**/__tests__/**/*.js'],
        languageOptions: {
            globals: {
                describe: 'readonly',
                it: 'readonly',
                test: 'readonly',
                expect: 'readonly',
                beforeEach: 'readonly',
                afterEach: 'readonly',
                jest: 'readonly',
                require: 'readonly',
                module: 'readonly',
                process: 'readonly'
            }
        },
        rules: {
            'no-console': 'off'
        }
    },
    {
        files: ['scripts/**/*.mjs'],
        languageOptions: {
            ecmaVersion: 'latest',
            sourceType: 'module',
            globals: {
                console: 'readonly',
                process: 'readonly',
                Buffer: 'readonly',
                URL: 'readonly',
                setTimeout: 'readonly',
                clearTimeout: 'readonly'
            }
        },
        rules: {
            'no-undef': 'error',
            'no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
            'no-eval': 'error',
            'no-implied-eval': 'error',
            'no-new-func': 'error'
        }
    }
];

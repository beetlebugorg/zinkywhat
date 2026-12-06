// @ts-check
import {themes as prismThemes} from 'prism-react-renderer';

/** @type {import('@docusaurus/types').Config} */
const config = {
  title: 'zinkywhat',
  tagline: 'A fast, dependency-free driver for the Pimoroni Inky wHAT.',

  url: 'https://beetlebugorg.github.io',
  baseUrl: '/zinkywhat/',

  organizationName: 'beetlebugorg',
  projectName: 'zinkywhat',

  onBrokenLinks: 'warn',

  markdown: {
    hooks: {
      onBrokenMarkdownLinks: 'warn',
    },
  },

  i18n: {
    defaultLocale: 'en',
    locales: ['en'],
  },

  plugins: [
    [
      './kit/plugin.js',
      {
        menu: {url: 'https://beetlebug.org/zinkywhat/', glyph: 'zw', name: 'zinkywhat', note: 'Inky wHAT driver'},
        glyph: 'zw',
        name: 'zinkywhat',
        links: [
          {href: '/', label: 'Docs', keep: true},
          {href: 'https://github.com/beetlebugorg/zinkywhat', label: 'GitHub'},
        ],
        sibs: [
        ],
      },
    ],
  ],

  presets: [
    [
      'classic',
      /** @type {import('@docusaurus/preset-classic').Options} */
      ({
        docs: {
          routeBasePath: '/',
          sidebarPath: './sidebars.js',
          editUrl: 'https://github.com/beetlebugorg/zinkywhat/tree/main/docs/',
        },
        blog: false,
        theme: {customCss: './src/css/custom.css'},
      }),
    ],
  ],

  themeConfig: {
    navbar: {
      title: 'zinkywhat',
      items: [
        {
          href: 'https://github.com/beetlebugorg/zinkywhat',
          label: 'GitHub',
          position: 'right',
        },
      ],
    },
    prism: {
      theme: prismThemes.github,
      darkTheme: prismThemes.dracula,
      additionalLanguages: ['bash'],
    },
  },
};

export default config;

// @ts-check
import {themes as prismThemes} from 'prism-react-renderer';

/** @type {import('@docusaurus/types').Config} */
const config = {
  title: 'zig-eink',
  tagline: 'A fast, dependency-free driver for the Pimoroni Inky wHAT.',

  url: 'https://beetlebugorg.github.io',
  baseUrl: '/zig-eink/',

  organizationName: 'beetlebugorg',
  projectName: 'zig-eink',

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

  presets: [
    [
      'classic',
      /** @type {import('@docusaurus/preset-classic').Options} */
      ({
        docs: {
          routeBasePath: '/',
          sidebarPath: './sidebars.js',
          editUrl: 'https://github.com/beetlebugorg/zig-eink/tree/main/docs/',
        },
        blog: false,
      }),
    ],
  ],

  themeConfig: {
    navbar: {
      title: 'zig-eink',
      items: [
        {
          href: 'https://github.com/beetlebugorg/zig-eink',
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

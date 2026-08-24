// @ts-check

/** @type {import('@docusaurus/plugin-content-docs').SidebarsConfig} */
const sidebars = {
  docs: [
    'intro',
    'getting-started',
    'cli',
    'canvas',
    {
      type: 'category',
      label: 'API',
      link: {type: 'doc', id: 'zig-api'},
      items: [
        'api/display',
        'api/framebuffer',
        'api/drawing',
        'api/presenter',
        'api/low-level',
      ],
    },
    'images',
    'panels',
    'refresh',
    'c-api',
    'troubleshooting',
  ],
};

export default sidebars;

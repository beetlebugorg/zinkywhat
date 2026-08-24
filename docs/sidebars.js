// @ts-check

/** @type {import('@docusaurus/plugin-content-docs').SidebarsConfig} */
const sidebars = {
  docs: [
    'intro',
    'getting-started',
    'cli',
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
    'troubleshooting',
  ],
};

export default sidebars;

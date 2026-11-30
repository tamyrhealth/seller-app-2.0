export function NavIcon({ name, className = 'h-4 w-4' }: { name: string; className?: string }) {
  const p = {
    viewBox: '0 0 24 24',
    className,
    fill: 'none',
    stroke: 'currentColor',
    strokeWidth: 1.8,
    strokeLinecap: 'round' as const,
    strokeLinejoin: 'round' as const,
    'aria-hidden': true,
  };
  switch (name) {
    case 'home':
      return (
        <svg {...p}>
          <path d="M4 11.5 12 4l8 7.5V20a1 1 0 0 1-1 1h-5v-6H10v6H5a1 1 0 0 1-1-1z" />
        </svg>
      );
    case 'chart':
      return (
        <svg {...p}>
          <path d="M4 19V5M4 19h16M8 15v-4M12 15V8M16 15v-7" />
        </svg>
      );
    case 'map':
      return (
        <svg {...p}>
          <path d="M9 4l6 2 5-2v16l-5 2-6-2-5 2V6z" />
          <path d="M9 4v16M15 6v16" />
        </svg>
      );
    case 'spark':
      return (
        <svg {...p}>
          <path d="M12 3l1.6 5.2L19 10l-5.4 1.8L12 17l-1.6-5.2L5 10l5.4-1.8z" />
        </svg>
      );
    case 'plus':
      return (
        <svg {...p}>
          <path d="M12 5v14M5 12h14" />
        </svg>
      );
    case 'list':
      return (
        <svg {...p}>
          <path d="M8 7h12M8 12h12M8 17h12M4 7h.01M4 12h.01M4 17h.01" />
        </svg>
      );
    case 'users':
      return (
        <svg {...p}>
          <circle cx="9" cy="8" r="3" />
          <path d="M3 19c.6-3 2.7-5 6-5s5.4 2 6 5" />
          <circle cx="17" cy="9" r="2.2" />
          <path d="M16.2 19c.4-1.8 1.6-3.2 3.8-3.8" />
        </svg>
      );
    case 'box':
      return (
        <svg {...p}>
          <path d="M3 8l9-4 9 4-9 4z" />
          <path d="M3 8v8l9 4 9-4V8" />
          <path d="M12 12v8" />
        </svg>
      );
    case 'warehouse':
      return (
        <svg {...p}>
          <path d="M3 10l9-6 9 6v11H3z" />
          <path d="M9 21v-7h6v7" />
        </svg>
      );
    case 'truck':
      return (
        <svg {...p}>
          <path d="M3 7h11v10H3zM14 11h4l3 3v3h-7z" />
          <circle cx="7" cy="18" r="1.6" />
          <circle cx="17" cy="18" r="1.6" />
        </svg>
      );
    case 'wallet':
      return (
        <svg {...p}>
          <rect x="3" y="6" width="18" height="13" rx="2" />
          <path d="M16 12h4" />
        </svg>
      );
    case 'menu':
      return (
        <svg {...p}>
          <path d="M4 7h16M4 12h16M4 17h16" />
        </svg>
      );
    case 'close':
      return (
        <svg {...p}>
          <path d="M6 6l12 12M18 6L6 18" />
        </svg>
      );
    default:
      return (
        <svg {...p}>
          <circle cx="12" cy="12" r="8" />
        </svg>
      );
  }
}

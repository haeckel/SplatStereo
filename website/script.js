document.addEventListener('DOMContentLoaded', () => {
    // Translation Data
    const translations = {
        'ja': {
            'meta-desc': 'SplatStereo - 次世代 AI 3D 空間再構成 & 立体視動画制作ツール',
            'title': 'SplatStereo | 次世代 AI 3D 空間再構成',
            'mac-exclusive': ' SplatStereo は macOS 専用アプリケーションです。',
            'nav-features': '機能',
            'nav-tech': 'テクノロジー',
            'nav-download': 'ダウンロード',
            'btn-get-beta': '無料ダウンロード',
            'hero-title': '<span>次元を超え、</span><br><span>空間を再構築する。</span>',
            'hero-version': 'v2.1.5 (2026.11.16)',
            'dev-status-badge': '現在開発中',
            'hero-subtitle': 'SplatStereo は、1枚 of 画像からシネマティックな 3D 空間を生成し、高度なカメラワークと立体視での体験を可能にする macOS 専用アプリケーションです。',
            'about-desc': 'このアプリは、Apple社の1枚の写真から立体的な3Dシーンを高速に生成するAI技術である「<a href="https://apple.github.io/ml-sharp/" target="_blank" class="tech-link">ml-sharp (SHARP)</a>」(Sharp Monocular View Synthesis in Less Than a Second) がリリースされたことを期に作成した実験的な個人開発のアプリケーション（非商用）であり、最先端の3D表現技術である 3D Gaussian Splatting を、ステレオスコピック（立体視）で体験・編集・書き出しすることに特化したツールです。',
            'btn-try-free': '今すぐ無料ダウンロード',
            'story-badge': 'Development Story',
            'story-title': 'AIと二人三脚で挑んだ、<br>奇妙で愛おしい開発の裏側。',
            'story-description': '人生初のMacアプリ「SplatStereo」をAI任せの「バイブコーディング」で開発した結果、作者の身に何が起きたのか？ 度重なるアップデートとドタバタ劇の裏に隠された、AIとの対話と情熱が織りなす開発エピソードをお届けします。',
            'story-btn-text': '開発ストーリーを読む (note)',
            'feat-header-title': '研ぎ澄まされた機能',
            'feat-header-subtitle': 'AI とグラフィックス技術の結晶が、クリエイティビティを加速させます。',
            'feat-1-title': '1枚の画像から 3D 空間を',
            'feat-1-desc': 'CoreML を活用した独自の AI モデルにより、静止画から一瞬で高精細な 3D Gaussian Splatting モデルを生成します。',
            'feat-2-title': '没入感を極める立体視',
            'feat-2-desc': 'SBS、アナグリフ、インターレースなど、多彩なステレオモードに対応。空間の奥行きをダイレクトに体験できます。',
            'feat-3-title': 'プロフェッショナルなカメラワーク',
            'feat-3-desc': '直感的なキーフレームエディタで、複雑なカメラパス、ズーム、フォーカス、深度を自由に操り、動画として書き出せます。',
            'feat-4-title': 'シームレスなプロジェクト管理',
            'feat-4-desc': 'すべての設定、カメラパス、AI モデルを一つのプロジェクトファイルに保存。いつでも作業を再開し、一括変換も可能です。',
            'tech-header-title': 'Powered by State-of-the-Art Tech',
            'tech-header-subtitle': 'Appleの「SHARP」テクノロジーを核とし、Appleシリコンに最適化された至高のパフォーマンス。',
            'about-sharp-content': `<p>SplatStereo は、Appleの研究チームが開発した最先端AI技術「<a href="https://apple.github.io/ml-sharp/" target="_blank" class="tech-link">SHARP</a>」 (Sharp Monocular View Synthesis in Less Than a Second) に対応しています。1枚の静止画から一瞬で3D空間を構築し、100 FPSを超える滑らかな描画と正確な奥行き表現を実現します。<br><span style="font-size: 0.9rem; color: #ff5e5e; display: block; margin-top: 10px;">※本アプリにAIモデルは同梱されていません。ユーザー自身がライセンス条項に同意の上でモデルをダウンロードして利用する「Bring Your Own Model (BYOM)」方式を採用しており、非商用（研究・実験目的）に限りご利用いただけます。</span></p>`,
            'upd-header-title': '更新履歴',
            'upd-header-subtitle': '安定性とパフォーマンスの向上のため、進化し続けます。',
            'upd-show-older': '過去の更新履歴を表示する (v1.x)',
            'upd-hide-older': '過去の更新履歴を閉じる',
            'dl-title': '体験を、今すぐ。',
            'dl-subtitle': 'SplatStereo v2.1.5 がリリースされました。',
            'btn-download': 'SplatStereo をダウンロード',
            'dl-support': 'Supported on macOS 14.0+ (Apple Silicon Required)',
            'dev-notice-box': '<strong>【開発中のソフトウェアに関するご注意】</strong><p>SplatStereo は現在も活発に開発・改良を続けているソフトウェアです。ダウンロードしてご利用いただくユーザーには、アプリの仕様向上およびデバッグ作業にお付き合いいただく形となります。不具合の発生や今後の仕様変更の可能性がありますので、あらかじめご了承のうえお試しください。</p>',
            'foot-doc': 'オンラインマニュアル',
            'foot-privacy': 'プライバシーポリシー',
            'foot-credits': '謝辞',
            'foot-instagram': 'Instagram',
            'disclaimer-title': '免責事項 / 開発状況・ライセンスに関するご注意',
            'disclaimer-content': '本アプリケーション（SplatStereo）は、現在開発中の実験的な個人開発プロジェクト（非商用）であり、いかなる商業的活動も行っておらず、将来的な商用化も意図していません。ダウンロードしてご利用いただくユーザーには、アプリの仕様向上およびデバッグ作業にお付き合いいただく形となりますため、動作の不安定さや仕様変更の可能性をあらかじめご了承ください。3DGS生成機能に使用されるAI技術「SHARP」およびそのモデルファイルは、Apple ML Research License（非商用・研究・実験目的限定）に準拠しています。アプリ内にモデルのバイナリや重みデータ（Weights）は同梱されておらず、ユーザー自身で公式リポジトリ等からダウンロードしてご利用いただく「Bring Your Own Model (BYOM)」方式を採用しています。',
            'lang-toggle': 'English'
        },
        'en': {
            'meta-desc': 'SplatStereo - Next-Gen AI 3D Spatial Reconstruction & Stereoscopic Video Production Tool',
            'title': 'SplatStereo | Next-Gen AI 3D Spatial Reconstruction',
            'mac-exclusive': ' SplatStereo is exclusively for macOS.',
            'nav-features': 'Features',
            'nav-tech': 'Technology',
            'nav-download': 'Download',
            'btn-get-beta': 'Free Download',
            'hero-title': '<span>Beyond Dimensions,</span><br><span>Reconstruct Space.</span>',
            'hero-version': 'v2.1.5 (2026.11.16)',
            'dev-status-badge': 'In Development',
            'hero-subtitle': 'SplatStereo is a macOS-exclusive application that generates cinematic 3D spaces from a single image, enabling advanced camera work and stereoscopic experiences.',
            'about-desc': 'Developed following the release of Apple\'s "<a href="https://apple.github.io/ml-sharp/" target="_blank" class="tech-link">ml-sharp (SHARP)</a>" (Sharp Monocular View Synthesis in Less Than a Second), an AI technology that rapidly generates 3D scenes from a single photograph, SplatStereo is an experimental, non-commercial personal project created as a specialized tool for experiencing, editing, and exporting state-of-the-art 3D Gaussian Splatting in stereoscopic view.',
            'btn-try-free': 'Download for Free',
            'story-badge': 'Behind The Scenes',
            'story-title': 'The Behind-the-Scenes Journey:<br>Developing SplatStereo with AI.',
            'story-description': 'What happens when a non-programmer tries to build their very first macOS app using AI-driven "Vibe Coding"? Dive into this humorous and passionate behind-the-scenes article detailing the struggles and love that shaped SplatStereo.',
            'story-btn-text': 'Read Development Story (note)',
            'feat-header-title': 'Refined Features',
            'feat-header-subtitle': 'The fusion of AI and graphics technology accelerates your creativity.',
            'feat-1-title': '3D Spaces from a Single Image',
            'feat-1-desc': 'Generate high-definition 3D Gaussian Splatting models from stills in seconds using our proprietary CoreML-powered AI model.',
            'feat-2-title': 'Immersive Stereoscopic Vision',
            'feat-2-desc': 'Supports various stereo modes including SBS, Anaglyph, and Interlaced. Experience spatial depth directly.',
            'feat-3-title': 'Professional Camera Work',
            'feat-3-desc': 'Freely control complex camera paths, zoom, focus, and depth with an intuitive keyframe editor and export them as videos.',
            'feat-4-title': 'Seamless Project Management',
            'feat-4-desc': 'Save all settings, camera paths, and AI models in a single project file. Resume work anytime and batch convert with ease.',
            'tech-header-title': 'Powered by State-of-the-Art Tech',
            'tech-header-subtitle': 'Optimized for Apple Silicon, centered around Apple Research\'s "SHARP" technology.',
            'about-sharp-content': `<p>SplatStereo supports the cutting-edge "<a href="https://apple.github.io/ml-sharp/" target="_blank" class="tech-link">SHARP</a>" (Sharp Monocular View Synthesis in Less Than a Second) technology. It enables instant 3D reconstruction from a single photo with 100+ FPS rendering and precise metric depth.<br><span style="font-size: 0.9rem; color: #ff5e5e; display: block; margin-top: 10px;">*Note: The AI model weights are not bundled with this application. It utilizes a "Bring Your Own Model" (BYOM) approach where users download and install the model individually under Apple\'s non-commercial research license terms.</span></p>`,
            'upd-header-title': 'What\'s New',
            'upd-header-subtitle': 'Continuous evolution for stability and performance.',
            'upd-show-older': 'View older release notes (v1.x)',
            'upd-hide-older': 'Hide older release notes',
            'dl-title': 'Experience it, Right Now.',
            'dl-subtitle': 'SplatStereo v2.1.5 has been released.',
            'btn-download': 'Download SplatStereo',
            'dl-support': 'Supported on macOS 14.0+ (Apple Silicon Required)',
            'dev-notice-box': '<strong>[Development Status Notice]</strong><p>SplatStereo is currently under active development. Users who download and run this application will be participating in ongoing specification improvements and debugging. Please expect potential bugs, instability, and evolving specifications.</p>',
            'foot-doc': 'Online Manual',
            'foot-privacy': 'Privacy Policy',
            'foot-credits': 'Acknowledgments',
            'foot-instagram': 'Instagram',
            'disclaimer-title': 'Disclaimer, Development Status & Licensing Note',
            'disclaimer-content': 'SplatStereo is an experimental, non-commercial personal project currently under active development and is not intended for any commercial activities. Users who download and use this application will be participating in ongoing specification improvements and debugging; please expect potential bugs or specification changes. The "SHARP" AI technology and its pre-trained models used for 3DGS generation are subject to the Apple ML Research License (strictly limited to non-commercial research and experimental use). The AI model files are not bundled with this application; it utilizes a Bring Your Own Model (BYOM) framework where users download and install the model individually under their own responsibility.',
            'lang-toggle': '日本語',
            'about-sharp-content': `<h3>About ml-sharp (SHARP) Technology</h3><p>At its core, SplatStereo utilizes the cutting-edge AI technology "<a href="https://apple.github.io/ml-sharp/" target="_blank" class="tech-link">SHARP</a>" (Sharp Monocular View Synthesis in Less Than a Second) developed by Apple Research.</p><div class="sharp-features"><ul><li><strong>Ultra-Fast Generation</strong>: Reconstructs a full 3D scene from a single photograph in less than a second using instantaneous neural network inference.</li><li><strong>Real-Time Rendering</strong>: The resulting 3D Gaussian Splatting models can be rendered at over 100 FPS on standard GPUs with photorealistic quality.</li><li><strong>Metric Accuracy</strong>: Maintains absolute metric scale, supporting authentic depth experiences and precise camera movements.</li><li><strong>Next-Gen Generalization</strong>: Leverages robust zero-shot learning to deliver consistent, high-quality reconstruction across any scene.</li></ul></div><p style="font-size: 0.9rem; color: #ff5e5e; margin-top: 15px; border-top: 1px solid rgba(255,255,255,0.1); padding-top: 15px;">*Disclaimer: All SHARP technology features require users to download the official models separately. This application is an experimental, non-commercial prototype and is not affiliated with Apple Inc.</p>`
        }
    };

    const urlLang = new URLSearchParams(window.location.search).get('lang');
    let currentLang = (urlLang === 'ja' || urlLang === 'en')
        ? urlLang
        : (localStorage.getItem('preferred-lang') || 'ja');
    let isOlderUpdatesOpen = false;
    let changelogData = null;
    let changelogPromise = null;

    const loadChangelog = async () => {
        if (changelogData) return changelogData;
        if (!changelogPromise) {
            changelogPromise = fetch('changelog.json?v=2.1.4')
                .then(res => {
                    if (!res.ok) throw new Error(`HTTP ${res.status}`);
                    return res.json();
                })
                .then(data => {
                    changelogData = data;
                    return data;
                })
                .catch(err => {
                    console.warn('Failed to load changelog.json:', err);
                    changelogPromise = null;
                    return null;
                });
        }
        return changelogPromise;
    };

    const renderChangelogEntries = (container, entries, lang) => {
        if (!container || !Array.isArray(entries)) return;
        const fragment = document.createDocumentFragment();
        entries.forEach(entry => {
            const isUpdateCard = entry.cardClass === 'update-card';
            const card = document.createElement('div');
            card.className = isUpdateCard ? 'update-card' : 'changelog-item';

            const header = document.createElement('div');
            header.className = isUpdateCard ? 'update-header' : 'version-header';

            const verTag = document.createElement('span');
            verTag.className = 'version-tag';
            verTag.textContent = entry.version;

            const dateTag = document.createElement('span');
            dateTag.className = isUpdateCard ? 'update-date' : 'version-date';
            dateTag.textContent = entry.date;

            header.append(verTag, dateTag);

            const ul = document.createElement('ul');
            ul.className = isUpdateCard ? 'update-list' : 'change-list';
            const items = (entry[lang] && entry[lang].length ? entry[lang] : entry.ja) || [];
            items.forEach(text => {
                const li = document.createElement('li');
                li.textContent = text;
                ul.appendChild(li);
            });

            card.append(header, ul);
            fragment.appendChild(card);
        });
        container.replaceChildren(fragment);
    };

    const renderVisibleChangelog = async (lang) => {
        const data = await loadChangelog();
        if (!data) return;
        renderChangelogEntries(document.getElementById('recentUpdates'), data.recent, lang);
        if (isOlderUpdatesOpen) {
            renderChangelogEntries(document.getElementById('olderUpdatesList'), data.older, lang);
        }
    };

    const updateToggleBtnText = (lang) => {
        const key = isOlderUpdatesOpen ? 'upd-hide-older' : 'upd-show-older';
        const text = translations[lang] && translations[lang][key] 
            ? translations[lang][key] 
            : (isOlderUpdatesOpen ? '過去の更新履歴を閉じる' : '過去の更新履歴を表示する (v1.x)');
        document.querySelectorAll('.toggle-older-text').forEach(el => {
            el.textContent = text;
        });
    };

    const updateContent = (lang) => {
        document.querySelectorAll('[data-i18n]').forEach(element => {
            const key = element.getAttribute('data-i18n');
            if (translations[lang][key]) {
                if (element.tagName === 'META') {
                    element.setAttribute('content', translations[lang][key]);
                } else {
                    element.innerHTML = translations[lang][key];
                }

                // Handle version badge
                if (key === 'hero-version') {
                    const versionText = translations[lang][key];
                    const dateMatch = versionText.match(/(\d{4})\.(\d{2})\.(\d{2})/);
                    if (dateMatch) {
                        const [_, year, month, day] = dateMatch;
                        const today = new Date();
                        // Use local date for comparison
                        const isToday = today.getFullYear() === parseInt(year) && 
                                        (today.getMonth() + 1) === parseInt(month) && 
                                        today.getDate() === parseInt(day);
                        
                        if (isToday) {
                            const badgeText = lang === 'ja' ? '本日更新！' : 'Updated Today!';
                            element.innerHTML = `${versionText} <span class="new-update-badge">${badgeText}</span>`;
                        }
                    }
                }
            }
        });
        
        // Update documentation link based on language
        document.querySelectorAll('[data-i18n="foot-doc"]').forEach(link => {
            link.href = lang === 'ja' ? 'docs.html' : 'docs_en.html';
        });
        
        // Update story link based on language
        document.querySelectorAll('.btn-story').forEach(link => {
            link.href = lang === 'ja' ? 'https://note.com/haeckel/n/na40e7c213262?sub_rt=share_sb' : 'https://note.com/haeckel/n/na40e7c213262?hl=en';
        });
        
        const langToggle = document.getElementById('lang-toggle');
        if (langToggle) {
            langToggle.textContent = translations[lang]['lang-toggle'];
        }
        
        document.documentElement.lang = lang;
        localStorage.setItem('preferred-lang', lang);
        updateToggleBtnText(lang);
        renderVisibleChangelog(lang);
    };

    const langToggleBtn = document.getElementById('lang-toggle');
    if (langToggleBtn) {
        langToggleBtn.addEventListener('click', () => {
            currentLang = currentLang === 'ja' ? 'en' : 'ja';
            updateContent(currentLang);
        });
    }

    // Initialize content
    updateContent(currentLang);

    // Reveal elements on scroll
    const revealElements = document.querySelectorAll('.reveal');
    
    const revealOnScroll = () => {
        const windowHeight = window.innerHeight;
        const revealPoint = 150;
        
        revealElements.forEach(element => {
            const revealTop = element.getBoundingClientRect().top;
            
            if (revealTop < windowHeight - revealPoint) {
                element.classList.add('active');
            }
        });
    };
    
    window.addEventListener('scroll', revealOnScroll);
    revealOnScroll();
    
    // Smooth scrolling
    document.querySelectorAll('a[href^="#"]').forEach(anchor => {
        anchor.addEventListener('click', function (e) {
            e.preventDefault();
            const targetId = this.getAttribute('href');
            if (targetId === '#') return;
            const targetElement = document.querySelector(targetId);
            if (targetElement) {
                window.scrollTo({
                    top: targetElement.offsetTop - 80,
                    behavior: 'smooth'
                });
            }
        });
    });
    


    // Toggle older updates (v1.x)
    const toggleOlderBtn = document.getElementById('toggleOlderUpdatesBtn');
    const toggleOlderBtnBottom = document.getElementById('toggleOlderUpdatesBottomBtn');
    const olderUpdates = document.getElementById('olderUpdates');

    const toggleOlderUpdates = async () => {
        if (!olderUpdates) return;
        isOlderUpdatesOpen = !isOlderUpdatesOpen;
        if (isOlderUpdatesOpen) {
            const data = await loadChangelog();
            if (data) {
                renderChangelogEntries(document.getElementById('olderUpdatesList'), data.older, currentLang);
            }
            olderUpdates.style.display = 'block';
            olderUpdates.classList.add('open');
            toggleOlderBtn?.classList.add('open');
            toggleOlderBtn?.setAttribute('aria-expanded', 'true');
            toggleOlderBtnBottom?.classList.add('open');
            toggleOlderBtnBottom?.setAttribute('aria-expanded', 'true');
        } else {
            olderUpdates.style.display = 'none';
            olderUpdates.classList.remove('open');
            toggleOlderBtn?.classList.remove('open');
            toggleOlderBtn?.setAttribute('aria-expanded', 'false');
            toggleOlderBtnBottom?.classList.remove('open');
            toggleOlderBtnBottom?.setAttribute('aria-expanded', 'false');
            // 閉じた際にトグルボタン位置へスムーズにスクロール
            if (toggleOlderBtn) {
                const rect = toggleOlderBtn.getBoundingClientRect();
                if (rect.top < 0 || rect.bottom > window.innerHeight) {
                    toggleOlderBtn.scrollIntoView({ behavior: 'smooth', block: 'center' });
                }
            }
        }
        updateToggleBtnText(currentLang);
    };

    if (toggleOlderBtn) {
        toggleOlderBtn.addEventListener('click', toggleOlderUpdates);
    }
    if (toggleOlderBtnBottom) {
        toggleOlderBtnBottom.addEventListener('click', toggleOlderUpdates);
    }

    console.log('SplatStereo landing page active with dynamic CounterAPI support.');
});

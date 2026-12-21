/**
 * Projects exported for the Web expose the :js:class:`Engine` class to the JavaScript environment, that allows
 * fine control over the engine's start-up process.
 *
 * This API is built in an asynchronous manner and requires basic understanding
 * of `Promises <https://developer.mozilla.org/en-US/docs/Web/JavaScript/Guide/Using_promises>`__.
 *
 * @module Engine
 * @header Web export JavaScript reference
 */
const Engine = (function () {
	const preloader = new Preloader();

	let loadPromise = null;
	let loadPath = '';
	let initPromise = null;

	/**
	 * @classdesc The ``Engine`` class provides methods for loading and starting exported projects on the Web. For default export
	 * settings, this is already part of the exported HTML page. To understand practical use of the ``Engine`` class,
	 * see :ref:`Custom HTML page for Web export <doc_customizing_html5_shell>`.
	 *
	 * @description Create a new Engine instance with the given configuration.
	 *
	 * @global
	 * @constructor
	 * @param {?EngineConfig} initConfig The initial config for this instance.
	 */
	function Engine(initConfig) { // eslint-disable-line no-shadow
		this.config = new InternalConfig(initConfig);
		this.rtenv = null;
		this.initialBaseURI = (typeof document !== 'undefined' && document.baseURI) ? document.baseURI : '';
	}

	/**
	 * Load the engine from the specified base path.
	 *
	 * @export
	 * @param {string} basePath Base path of the engine to load.
	 * @param {number=} [size=0] The file size if known.
	 * @return {!Promise} A Promise that resolves once the engine is loaded.
	 *
	 * @function Engine.load
	 */
	Engine.load = function (basePath, size, gzip = false) {
		if (loadPromise == null) {
			loadPath = basePath;
			loadPromise = preloader.loadPromise(`${loadPath}.wasm`, size, true, gzip);
			requestAnimationFrame(preloader.animateProgress);
		}
		return loadPromise;
	};

	/**
	 * Unload the engine to free memory.
	 *
	 * This method will be called automatically depending on the configuration. See :js:attr:`unloadAfterInit`.
	 *
	 * @export
	 * @function Engine.unload
	 */
	Engine.unload = function () {
		loadPromise = null;
	};

	/**
	 * Safe Engine constructor, creates a new prototype for every new instance to avoid prototype pollution.
	 * @ignore
	 * @constructor
	 */
	function SafeEngine(initConfig) {
		const proto = /** @lends Engine.prototype */ {
			/**
			 * Initialize the engine instance. Optionally, pass the base path to the engine to load it,
			 * if it hasn't been loaded yet. See :js:meth:`Engine.load`.
			 *
			 * @export
			 * @param {string=} basePath Base path of the engine to load.
			 * @return {!Promise} A Promise that resolves once the engine is loaded and initialized.
			 */
			init: function (basePath) {
				if (initPromise) {
					return initPromise;
				}
				if (loadPromise == null) {
					if (!basePath) {
						initPromise = Promise.reject(new Error('A base path must be provided when calling `init` and the engine is not loaded.'));
						return initPromise;
					}
					const wasmName = `${basePath}.wasm`;
					const wasmGzip = Array.isArray(this.config.gzipFiles) && this.config.gzipFiles.indexOf(wasmName) !== -1;
					Engine.load(basePath, this.config.fileSizes[wasmName], wasmGzip);
				}
				const me = this;
				function doInit(promise) {
					// Care! Promise chaining is bogus with old emscripten versions.
					// This caused a regression with the Mono build (which uses an older emscripten version).
					// Make sure to test that when refactoring.
					return new Promise(function (resolve, reject) {
						promise.then(function (response) {
							const cloned = new Response(response.clone().body, { 'headers': [['content-type', 'application/wasm']] });
							Godot(me.config.getModuleConfig(loadPath, cloned)).then(function (module) {
								const paths = me.config.persistentPaths;
								module['initFS'](paths).then(function (err) {
									me.rtenv = module;
									if (me.config.unloadAfterInit) {
										Engine.unload();
									}
									resolve();
								});
							});
						});
					});
				}
				preloader.setProgressFunc(this.config.onProgress);
				initPromise = doInit(loadPromise);
				return initPromise;
			},

			/**
			 * Load a file so it is available in the instance's file system once it runs. Must be called **before** starting the
			 * instance.
			 *
			 * If not provided, the ``path`` is derived from the URL of the loaded file.
			 *
			 * @param {string|!ArrayBuffer} file The file to preload.
			 *
			 * If a ``string`` the file will be loaded from that path.
			 *
			 * If an ``ArrayBuffer`` or a view on one, the buffer will used as the content of the file.
			 *
			 * @export
			 * @param {string=} path Path by which the file will be accessible. Required, if ``file`` is not a string.
			 * @return {!Promise} A Promise that resolves once the file is loaded.
			 */
			preloadFile: function (file, path) {
				const size = typeof (file) == 'string' ? this.config.fileSizes[file] : 0;
				const isGzip = typeof (file) == 'string' && Array.isArray(this.config.gzipFiles) && this.config.gzipFiles.indexOf(file) !== -1;
				return preloader.preload(file, path, size, isGzip);
			},

			/**
			 * Start the engine instance using the given override configuration (if any).
			 * :js:meth:`startGame <Engine.prototype.startGame>` can be used in typical cases instead.
			 *
			 * This will initialize the instance if it is not initialized. For manual initialization, see :js:meth:`init <Engine.prototype.init>`.
			 * The engine must be loaded beforehand.
			 *
			 * Fails if a canvas cannot be found on the page, or not specified in the configuration.
			 *
			 * @export
			 * @param {?EngineConfig} override An optional configuration override.
			 * @return {!Promise} A Promise that resolves once the engine started.
			 */
			start: function (override) {
				this.config.update(override);
				const me = this;
				return me.init().then(function () {
					if (!me.rtenv) {
						return Promise.reject(new Error('The engine must be initialized before it can be started'));
					}

					let config = {};
					try {
						config = me.config.getGodotConfig(function () {
							me.rtenv = null;
						});
					} catch (e) {
						return Promise.reject(e);
					}
					// Godot configuration.
					me.rtenv['initConfig'](config);

					// Preload GDExtension libraries.
					if (me.config.gdextensionLibs.length > 0 && !me.rtenv['loadDynamicLibrary']) {
						return Promise.reject(new Error('GDExtension libraries are not supported by this engine version. '
							+ 'Enable "Extensions Support" for your export preset and/or build your custom template with "dlink_enabled=yes".'));
					}
					return new Promise(function (resolve, reject) {
						const runMain = function () {
							for (const file of preloader.preloadedFiles) {
								me.rtenv['copyToFS'](file.path, file.buffer);
							}
							preloader.preloadedFiles.length = 0; // Clear memory
							me.rtenv['callMain'](me.config.args);
							initPromise = null;
							me.installServiceWorker();
							resolve();
						};
						// Yield one frame (bounded so background tabs do not stall) so the HTML shell
						// can paint its post-download "initializing" status before synchronous callMain().
						let started = false;
						const startOnce = function () {
							if (started) {
								return;
							}
							started = true;
							runMain();
						};
						if (typeof requestAnimationFrame === 'function') {
							requestAnimationFrame(startOnce);
							setTimeout(startOnce, 50);
						} else {
							setTimeout(startOnce, 0);
						}
					});
				});
			},

			/**
			 * Start the game instance using the given configuration override (if any).
			 *
			 * This will initialize the instance if it is not initialized. For manual initialization, see :js:meth:`init <Engine.prototype.init>`.
			 *
			 * This will load the engine if it is not loaded, and preload the main pck.
			 *
			 * This method expects the initial config (or the override) to have both the :js:attr:`executable` and :js:attr:`mainPack`
			 * properties set (normally done by the editor during export).
			 *
			 * @export
			 * @param {?EngineConfig} override An optional configuration override.
			 * @return {!Promise} A Promise that resolves once the game started.
			 */
			startGame: function (override) {
				this.config.update(override);
				// Add main-pack argument.
				const exe = this.config.executable;
				const pack = this.config.mainPack || `${exe}.pck`;
				this.config.args = ['--main-pack', pack].concat(this.config.args);
				// Start and init with execName as loadPath if not inited.
				const me = this;
				let webgpuReady = Promise.resolve();
				if (me.config.renderingDriver === 'webgpu' && !me.config.preinitializedWebGPUDevice) {
					webgpuReady = Engine.requestWebGPUDevice(undefined, undefined, me.config.webgpuFallbackPolicy || 'allow_mobile', me.config.webgpuBindingProfile || 'auto').then(function (device) {
						me.config.preinitializedWebGPUDevice = device;
						if (typeof (me.config.onWebGPUDeviceLost) === 'function') {
							device.lost.then(function (info) {
								me.config.onWebGPUDeviceLost(info.reason || 'unknown', info.message || '');
							});
						}
					});
				}
				return webgpuReady.then(function () {
					const pending = [me.init(exe), me.preloadFile(pack, pack)];
					if (me.config.shaderPack) {
						pending.push(me.preloadFile(me.config.shaderPack, me.config.shaderPack));
					}
					if (me.config.renderingDriver === 'webgpu') {
						const dev = me.config.preinitializedWebGPUDevice;
						const devLimits = (dev && dev.limits) ? dev.limits : {};
						const isHighProfile = (devLimits['maxSampledTexturesPerShaderStage'] || 16) >= 48
							&& (devLimits['maxStorageBuffersPerShaderStage'] || 8) >= 10;
						const profileShaderPack = isHighProfile ? me.config.shaderPackHigh : me.config.shaderPackCompact;
						if (profileShaderPack) {
							pending.push(me.preloadFile(profileShaderPack, profileShaderPack));
						}
					}
					return Promise.all(pending).then(function () {
						const started = me.start.apply(me);
						if (me.config.shaderExtras) {
							me.loadShaderExtras(me.config.shaderExtras);
						}
						return started;
					});
				});
			},

			/**
			 * Fetch deferred shader cache extras in the background and place them in Emscripten's FS.
			 *
			 * @export
			 * @param {string} url The extras archive URL (``<name>.shaders_extra.bin``).
			 * @return {!Promise} Resolves when installed or on non-fatal fetch failure.
			 */
			loadShaderExtras: function (url) {
				const me = this;
				const isGzip = Array.isArray(me.config.gzipFiles) && me.config.gzipFiles.indexOf(url) !== -1;
				const fetchUrl = isGzip ? `${url}.gz` : url;
				return fetch(fetchUrl).then(function (response) {
					if (!response.ok) {
						return null;
					}
					if (isGzip) {
						const enc = (response.headers.get('content-encoding') || '').toLowerCase();
						if (enc.indexOf('gzip') === -1 && typeof (DecompressionStream) !== 'undefined') {
							return new Response(response.body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
						}
					}
					return response.arrayBuffer();
				}).then(function (buffer) {
					if (buffer && me.rtenv) {
						me.rtenv['copyToFS']('/godot_shader_cache_extras.bin', buffer);
					}
				}).catch(function () {
					// Non-fatal: missing extras fall back to runtime shader compilation.
				});
			},

			/**
			 * Create a file at the specified ``path`` with the passed as ``buffer`` in the instance's file system.
			 *
			 * @export
			 * @param {string} path The location where the file will be created.
			 * @param {!ArrayBuffer} buffer The content of the file.
			 */
			copyToFS: function (path, buffer) {
				if (this.rtenv == null) {
					throw new Error('Engine must be inited before copying files');
				}
				this.rtenv['copyToFS'](path, buffer);
			},

			/**
			 * Request that the current instance quit.
			 *
			 * This is akin the user pressing the close button in the window manager, and will
			 * have no effect if the engine has crashed, or is stuck in a loop.
			 *
			 * @export
			 */
			requestQuit: function () {
				if (this.rtenv) {
					this.rtenv['request_quit']();
				}
			},

			/**
			 * Forcibly exit the current instance.
			 *
			 * This is akin to terminating the process on a regular OS, and *may* be able to terminate
			 * the engine and free resources even if the engine has crashed, or is stuck in a loop.
			 *
			 * @export
			 */
			forceQuit: function () {
				if (this.rtenv) {
					this.rtenv['force_quit']();
				}
			},

			/**
			 * Editor-Only.
			 *
			 * Adds a new EditorDebuggerSession connected via the given port.
			 *
			 * @export
			 * @param {!MessagePort} port The port used for the debugger session.
			 */
			addDebuggerSession: function (port) {
				if (this.rtenv) {
					this.rtenv['add_debugger_session'](port);
				}
			},

			/**
			 * Install the progressive-web app service worker.
			 *
			 * @export
			 * @return {!Promise} The service worker registration promise.
			 */
			installServiceWorker: function () {
				if (this.config.serviceWorker && 'serviceWorker' in navigator) {
					try {
						let swUrl = this.config.serviceWorker;
						if (this.initialBaseURI) {
							try {
								swUrl = new URL(swUrl, this.initialBaseURI).href;
							} catch (urlErr) {
								// Fall back to the configured relative URL.
							}
						}
						return navigator.serviceWorker.register(swUrl);
					} catch (e) {
						return Promise.reject(e);
					}
				}
				return Promise.resolve();
			},
		};

		Engine.prototype = proto;
		return new Engine(initConfig);
	}

	/**
	 * Request a WebGPU adapter and device configured for Godot's RenderingDevice driver.
	 *
	 * @param {!GPURequestAdapterOptions=} adapterOptions Optional adapter options.
	 * @param {!GPUDeviceDescriptor=} deviceDescriptor Optional device descriptor.
	 * @param {string=} fallbackPolicy Optional fallback policy (``'allow_mobile'``, ``'strict_forward_plus'``, ``'webgl_redirect'``).
	 * @param {string=} bindingProfile Optional binding profile (``'auto'``, ``'high'``, ``'compact'``).
	 * @returns {!Promise<!GPUDevice>} A promise resolving to the GPU device.
	 * @function Engine.requestWebGPUDevice
	 */
	Engine.requestWebGPUDevice = function (adapterOptions, deviceDescriptor, fallbackPolicy, bindingProfile) {
		if (typeof navigator === 'undefined' || !navigator.gpu) {
			return Promise.reject(new Error(
				'WebGPU is not supported in this browser.\n'
				+ 'Try using a recent version of Chrome, Edge, Firefox, or Safari 26+.'
			));
		}
		let forcedProfile = (bindingProfile === 'compact') ? 'compact' : '';
		try {
			if (typeof window !== 'undefined' && window.location && window.location.search) {
				const queryProfile = new URLSearchParams(window.location.search).get('webgpu_profile') || '';
				if (queryProfile) {
					forcedProfile = queryProfile;
				}
			}
		} catch (e) { /* Ignore malformed query */ }
		return navigator.gpu.requestAdapter(adapterOptions || {
			powerPreference: 'high-performance',
		}).then(function (adapter) {
			if (!adapter) {
				return Promise.reject(new Error(
					'WebGPU adapter not found. Your GPU or browser configuration may not support WebGPU.'
				));
			}
			const adapterLimits = adapter.limits || {};
			const effectiveMaxTextures = forcedProfile === 'compact'
				? 16
				: (adapterLimits['maxSampledTexturesPerShaderStage'] || 16);
			const effectiveMaxStorageBuffers = forcedProfile === 'compact'
				? 8
				: (adapterLimits['maxStorageBuffersPerShaderStage'] || 8);
			const profile = (effectiveMaxTextures >= 48 && effectiveMaxStorageBuffers >= 10) ? 'high' : 'compact';

			if (fallbackPolicy === 'strict_forward_plus' && (effectiveMaxTextures < 48 || effectiveMaxStorageBuffers < 10)) {
				return Promise.reject(new Error(
					'Forward+ WebGPU requires at least 48 sampled textures and 10 storage buffers per shader stage, '
					+ `but this device provides ${effectiveMaxTextures} textures and ${effectiveMaxStorageBuffers} storage buffers (profile=${profile}).`
				));
			}

			const desc = /** @type {!GPUDeviceDescriptor} */ (deviceDescriptor || {
				requiredFeatures: [],
			});
			const optionalFeatures = [
				'timestamp-query',
				'readonly-and-readwrite-storage-textures',
				'texture-formats-tier1',
				'texture-formats-tier2',
				'float32-filterable',
				'float32-blendable',
				'rg11b10ufloat-renderable',
				'clip-distances',
				'dual-source-blending',
				'depth32float-stencil8',
				'subgroups',
				'texture-compression-bc',
				'texture-compression-etc2',
				'texture-compression-astc',
				'multi-draw-indirect',
				'depth-clip-control',
			];
			for (let i = 0; i < optionalFeatures.length; i++) {
				if (adapter.features.has(optionalFeatures[i])) {
					desc.requiredFeatures = (desc.requiredFeatures || []).concat([optionalFeatures[i]]);
				}
			}
			desc.requiredLimits = desc.requiredLimits || {};
			if (forcedProfile === 'compact') {
				desc.requiredLimits['maxSampledTexturesPerShaderStage'] = 16;
				desc.requiredLimits['maxStorageBuffersPerShaderStage'] = 8;
				desc.requiredLimits['maxStorageTexturesPerShaderStage'] = 4;
				desc.requiredLimits['maxComputeInvocationsPerWorkgroup'] = 256;
				const compactPassthroughLimits = [
					'maxStorageBufferBindingSize',
					'maxBufferSize',
					'maxUniformBufferBindingSize',
					'maxTextureDimension1D',
					'maxTextureDimension2D',
					'maxTextureDimension3D',
					'maxTextureArrayLayers',
					'maxColorAttachmentBytesPerSample',
				];
				for (let li = 0; li < compactPassthroughLimits.length; li++) {
					const key = compactPassthroughLimits[li];
					if (adapterLimits[key] !== undefined && desc.requiredLimits[key] === undefined) {
						desc.requiredLimits[key] = adapterLimits[key];
					}
				}
			} else {
				const limitsToRequest = [
					'maxStorageBuffersPerShaderStage',
					'maxStorageBufferBindingSize',
					'maxBufferSize',
					'maxUniformBufferBindingSize',
					'maxUniformBuffersPerShaderStage',
					'maxSampledTexturesPerShaderStage',
					'maxSamplersPerShaderStage',
					'maxColorAttachments',
					'maxBindGroups',
					'maxStorageTexturesPerShaderStage',
					'maxComputeInvocationsPerWorkgroup',
					'maxComputeWorkgroupSizeX',
					'maxComputeWorkgroupSizeY',
					'maxComputeWorkgroupSizeZ',
					'maxComputeWorkgroupStorageSize',
					'maxInterStageShaderVariables',
					'maxInterStageShaderComponents',
					'maxTextureDimension1D',
					'maxTextureDimension2D',
					'maxTextureDimension3D',
					'maxTextureArrayLayers',
					'maxColorAttachmentBytesPerSample',
				];
				for (let li = 0; li < limitsToRequest.length; li++) {
					const key = limitsToRequest[li];
					if (adapterLimits[key] !== undefined && desc.requiredLimits[key] === undefined) {
						desc.requiredLimits[key] = adapterLimits[key];
					}
				}
			}
			return adapter.requestDevice(desc).then(function (device) {
				console.log(`[Godot] WebGPU device negotiated (profile=${profile}, maxSampledTexturesPerShaderStage=${device.limits['maxSampledTexturesPerShaderStage']}, maxStorageBuffersPerShaderStage=${device.limits['maxStorageBuffersPerShaderStage']}, maxStorageTexturesPerShaderStage=${device.limits['maxStorageTexturesPerShaderStage']})`); // eslint-disable-line no-console
				device.lost.then(function (info) {
					const reason = info.reason || 'unknown';
					const msg = info.message || '';
					console.error(`[Godot] WebGPU device lost (reason: ${reason}): ${msg}`); // eslint-disable-line no-console
					window['GODOT_WEBGPU_DEVICE_LOST'] = true;
				});
				device.addEventListener('uncapturederror', function (event) {
					const errorEvent = /** @type {!GPUUncapturedErrorEvent} */ (event);
					const err = errorEvent.error;
					const kind = (err && err.constructor && err.constructor.name) || 'UnknownError';
					const msg = (err && err.message) ? err.message : String(err);
					console.error(`[Godot] WebGPU uncaptured error: ${kind}: ${msg}`); // eslint-disable-line no-console
				});
				return device;
			});
		});
	};

	// Closure compiler exported static methods.
	SafeEngine['load'] = Engine.load;
	SafeEngine['unload'] = Engine.unload;
	SafeEngine['requestWebGPUDevice'] = Engine.requestWebGPUDevice;

	// Feature-detection utilities.
	SafeEngine['isWebGLAvailable'] = Features.isWebGLAvailable;
	SafeEngine['isWebGPUAvailable'] = Features.isWebGPUAvailable;
	SafeEngine['isFetchAvailable'] = Features.isFetchAvailable;
	SafeEngine['isSecureContext'] = Features.isSecureContext;
	SafeEngine['isCrossOriginIsolated'] = Features.isCrossOriginIsolated;
	SafeEngine['isSharedArrayBufferAvailable'] = Features.isSharedArrayBufferAvailable;
	SafeEngine['isAudioWorkletAvailable'] = Features.isAudioWorkletAvailable;
	SafeEngine['getMissingFeatures'] = Features.getMissingFeatures;

	return SafeEngine;
}());
if (typeof window !== 'undefined') {
	window['Engine'] = Engine;
}

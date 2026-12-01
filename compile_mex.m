function success = compile_mex()
% COMPILE_MEX Builds the ultra-fast C MEX mass spectrometry parser.
% Requires a C compiler configured in MATLAB (e.g. MinGW-w64 from Add-Ons).

    thisDir = fileparts(mfilename('fullpath'));
    origDir = pwd;
    cleanup = onCleanup(@() cd(origDir));
    cd(thisDir);

    fprintf('=======================================================\n');
    fprintf(' Compiling High-Speed C MEX Mass Spectrometry Engine   \n');
    fprintf('=======================================================\n');

    % Check if compiler is configured
    try
        cc = mex.getCompilerConfigurations('C', 'Selected');
    catch
        cc = [];
    end

    if isempty(cc)
        fprintf('\n[!] No C compiler detected in MATLAB.\n');
        if ismac
            fprintf('To enable the <1s C MEX parser on macOS:\n');
            fprintf('  1. Open macOS Terminal and run:  xcode-select --install\n');
            fprintf('  2. Restart MATLAB and re-run compile_mex.\n\n');
        elseif ispc
            fprintf('To enable the <1s C MEX parser on Windows, install MinGW-w64:\n');
            fprintf('  1. In MATLAB Desktop, go to the "Home" tab.\n');
            fprintf('  2. Click "Add-Ons" -> "Get Add-Ons".\n');
            fprintf('  3. Search for "MinGW" and install "MATLAB Support for MinGW-w64 C/C++ Compiler".\n');
            fprintf('  4. Re-run compile_mex after installation.\n\n');
        else
            fprintf('Install gcc / build-essential via your Linux package manager and re-run compile_mex.\n\n');
        end
        success = false;
        return;
    end

    fprintf('Using C Compiler: %s (%s)\n', cc.Name, cc.Version);
    fprintf('Compiling mex_parse_msdata.c + miniz.c ...\n');

    % Unload any loaded MEX instance from memory before overwriting
    clear mex;
    clear mex_parse_msdata;

    try
        mex('-O', 'mex_parse_msdata.c', 'miniz.c');
        fprintf('\n[OK] Compilation successful! mex_parse_msdata.%s created.\n', mexext);
        fprintf('parse_msdata will now automatically run the ultra-fast C engine.\n');
        success = true;
    catch ME
        fprintf('\n[X] Compilation failed: %s\n', ME.message);
        success = false;
    end
end

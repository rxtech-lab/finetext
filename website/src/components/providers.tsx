"use client";
import { ThemeProvider, createTheme, CssBaseline } from "@mui/material";
import { AppRouterCacheProvider } from "@mui/material-nextjs/v16-appRouter";
const theme = createTheme({
  palette: { primary: { main: "#195542" }, background: { default: "#fbfaf5", paper: "#ffffff" }, text: { primary: "#19382e", secondary: "#53675d" } },
  typography: { fontFamily: 'var(--sans)', button: { textTransform: "none", fontWeight: 600 } },
  shape: { borderRadius: 20 },
  components: {
    MuiButton: { defaultProps: { disableElevation: true }, styleOverrides: { root: { borderRadius: 100, padding: "12px 23px" } } },
    MuiDialog: { styleOverrides: { paper: { borderRadius: 28, padding: 8 } } },
  },
});
export function Providers({ children }: { children: React.ReactNode }) {
  return <AppRouterCacheProvider><ThemeProvider theme={theme}><CssBaseline />{children}</ThemeProvider></AppRouterCacheProvider>;
}
